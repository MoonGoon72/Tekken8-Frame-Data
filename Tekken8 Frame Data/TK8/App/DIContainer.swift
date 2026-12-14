//
//  DIContainer.swift
//  Tekken8 Frame Data
//
//  Created by 문영균 on 4/18/25.
//

import Combine
import UIKit

final class DIContainer {
    private static let hasCompletedOnboardingBeforeLaunch = OnboardingManager.hasCompletedOnboarding()
    private let frameDataCache: FrameDataCache
    private let coreDataManager: CoreDataManageable
    private let supabaseManager: SupabaseManageable
    private let userDefaultsManager: UserDefaultsManageable
    private let preference: CharacterLayoutPreference
    private let analytics: AnalyticsClient
    @MainActor private lazy var memoDraftStore = MemoDraftStore()
    @MainActor private lazy var purchases = AdRemovalPurchaseService(store: StoreKitAdRemovalStore())
    @MainActor private lazy var adRemovalPriceCampaign = AdRemovalPriceCampaign.load()
    @MainActor private lazy var ads = BannerAdService(purchases: purchases)
    @MainActor private lazy var memoRecoverySnapshotStore: any MemoRecoverySnapshotStoring =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            ? FileMemoRecoverySnapshotStore()
            : NoOpMemoRecoverySnapshotStore()
    @MainActor private lazy var memoCloudSync = MemoCloudSyncService(
        purchases: purchases,
        storage: CoreDataMemoSyncStorage(coreDataManager: coreDataManager),
        transport: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            ? CloudKitMemoSyncTransport()
            : NoOpMemoCloudSyncTransport(),
        preferences: UserDefaultsMemoCloudSyncPreferenceStore(manager: userDefaultsManager),
        snapshotStore: memoRecoverySnapshotStore,
        analytics: analytics
    )
    @MainActor lazy var appearance = AppAppearance(repository: DefaultAppThemeRepository(manager: userDefaultsManager))

    @MainActor func startCloudSyncIfNeeded() {
        Self.startCloudSyncIfNeeded(
            isTestHost: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
            snapshotStore: memoRecoverySnapshotStore
        ) { _ = memoCloudSync }
    }

    @MainActor static func startCloudSyncIfNeeded(
        isTestHost: Bool,
        snapshotStore: @autoclosure () -> any MemoRecoverySnapshotStoring,
        start: () -> Void
    ) {
        guard !isTestHost else { return }
        try? snapshotStore().prune()
        start()
    }

    @MainActor private func withBottomAd<T: BaseViewController>(_ controller: T, placement: BannerPlacement) -> T {
        controller.bannerAdHost = makeBottomAdHost(placement: placement)
        return controller
    }

    @MainActor private func makeBottomAdHost(placement: BannerPlacement, contentSpacing: CGFloat = 0) -> any ScreenAdHosting {
        return BannerAdHost(service: ads, placement: placement, analytics: analytics, contentSpacing: contentSpacing)
    }

    @MainActor func makeMemoCloudSyncSettingsViewModel() -> MemoCloudSyncSettingsViewModel {
        MemoCloudSyncSettingsViewModel(
            syncService: memoCloudSync,
            purchases: purchases,
            analytics: analytics
        )
    }

    @MainActor func makeMemoCloudSyncSettingsViewController() -> MemoCloudSyncSettingsViewController {
        MemoCloudSyncSettingsViewController(
            viewModel: makeMemoCloudSyncSettingsViewModel(),
            makePurchaseNotice: { [self] in makePurchaseNoticeViewController() },
            makeRecoverySnapshots: { [self] in makeMemoRecoverySnapshotListViewController() }
        )
    }

    @MainActor func makeMemoRecoverySnapshotListViewController() -> MemoRecoverySnapshotListViewController {
        let repository = makeMemoRepository()
        let listViewModel = MemoRecoverySnapshotListViewModel(
            snapshotStore: memoRecoverySnapshotStore,
            analytics: analytics
        )
        return MemoRecoverySnapshotListViewController(
            viewModel: listViewModel,
            makeDetailViewController: { [self] snapshot in
                let detailViewModel = MemoRecoverySnapshotDetailViewModel(
                    snapshot: snapshot,
                    snapshotStore: memoRecoverySnapshotStore,
                    memoRepository: repository,
                    syncService: memoCloudSync,
                    analytics: analytics
                )
                return MemoRecoverySnapshotDetailViewController(viewModel: detailViewModel)
            }
        )
    }

    @MainActor private func makeMemoRepository() -> DefaultMemoRepository {
        let syncService = memoCloudSync
        return DefaultMemoRepository(coreDataManager: coreDataManager) { change in
            Task { @MainActor [weak syncService] in
                syncService?.handleLocalChange(change)
            }
        }
    }

    @MainActor func makeSettingViewController() -> SettingViewController {
        withBottomAd(SettingViewController(analytics: analytics, ads: ads,
            purchaseViewModel: SettingsPurchaseViewModel(purchases: purchases),
            makePurchaseNotice: { [self] viewModel in makePurchaseNoticeViewController(viewModel: viewModel) },
            memoSyncViewModel: makeMemoCloudSyncSettingsViewModel(),
            makeMemoCloudSyncSettings: { [self] in makeMemoCloudSyncSettingsViewController() },
            appearance: appearance), placement: .settings)
    }

    @MainActor func makePurchaseNoticeViewController(
        viewModel: SettingsPurchaseViewModel? = nil,
        from notice: AdRemovalNoticeViewModel.Notice? = nil
    ) -> PurchaseNoticeViewController {
        let campaign: AdRemovalPriceCampaign? = if case .priceReduction? = notice { adRemovalPriceCampaign } else { nil }
        let model = viewModel ?? SettingsPurchaseViewModel(purchases: purchases, priceCampaign: campaign)
        return PurchaseNoticeViewController(viewModel: model) { presenter in
            SettingViewController.openSupportPage(from: presenter)
        }
    }

    init(analytics: AnalyticsClient? = nil) {
        let coreDataManager = CoreDataManager()
        self.coreDataManager = coreDataManager
        frameDataCache = FrameDataCache(coreData: coreDataManager)
        supabaseManager = SupabaseManager()
        userDefaultsManager = UserDefaultsManager()
        preference = CharacterLayoutPreference(manager: userDefaultsManager)
        self.analytics = analytics ?? (TK8AnalyticsCollectionPolicy.isEnabled
            ? FirebaseAnalyticsClient() : NoOpAnalyticsClient())
    }
    
    @MainActor func makeCharacterListViewController() -> CharacterListViewController {
        let repository = DefaultCharacterRepository(
            manager: supabaseManager,
            cache: frameDataCache
        )
        let viewModel = CharacterListViewModel(characterRepository: repository)
        let noticeModel = AdRemovalNoticeViewModel(purchases: purchases,
            repository: DefaultAdRemovalNoticeRepository(manager: userDefaultsManager),
            priceCampaign: adRemovalPriceCampaign,
            hasCompletedOnboardingBeforeLaunch: Self.hasCompletedOnboardingBeforeLaunch)
        let controller = CharacterListViewController(
            characterListViewModel: viewModel,
            container: self,
            preference: preference,
            analytics: analytics,
            adRemovalNoticeViewModel: noticeModel
        )
        controller.bannerAdHost = BannerAdHost(service: ads, placement: .characterList,
            analytics: analytics, accessoryView: controller.adRemovalNoticeView,
            onVisibilityChange: { [weak controller] in controller?.setAdRemovalBannerVisible($0) })
        return controller
    }
    
    @MainActor func makeMoveListViewController(character: Character) -> MoveListViewController {
        let repository = DefaultMoveRepository(manager: supabaseManager, cache: frameDataCache)
        let moveVideoRepository = DefaultMoveVideoRepository(
            dataSource: supabaseManager,
            urlBuilder: ConfiguredMoveVideoURLBuilder()
        )
        let viewModel = MoveListViewModel(moveRepository: repository, moveVideoRepository: moveVideoRepository)
        let controller = MoveListViewController(
            character: character,
            moveListViewModel: viewModel,
            container: self,
            analytics: analytics,
            moveVideoPlaybackURLProvider: DefaultMoveVideoPlaybackURLProvider(dataSource: supabaseManager),
            nativeAdService: ads
        )
        // A configured native unit replaces the move-list banner. Debug uses the
        // Google sample unit; Release becomes eligible only with valid real IDs.
        return ads.configuration.usesNativeMoveAds ? controller : withBottomAd(controller, placement: .moveList)
    }

    @MainActor func makeMoveVideoPlayerViewController(
        move: LocalizedMove, reference: MoveVideoReference, playbackURLProvider: MoveVideoPlaybackURLProviding
    ) -> MoveVideoPlayerViewController {
        let controller = MoveVideoPlayerViewController(move: move, reference: reference, playbackURLProvider: playbackURLProvider)
        controller.bannerAdHost = makeBottomAdHost(placement: .moveVideoDetail, contentSpacing: 12)
        return controller
    }

    @MainActor func makeMemoListViewController(characterListViewModel: any CharacterSelectable) -> MemoListViewController {
        let syncService = memoCloudSync
        let repository = makeMemoRepository()
        let controller = makeMemoListViewController(
            characterListViewModel: characterListViewModel,
            repository: repository,
            remoteChangesPublisher: syncService.remoteChangesPublisher,
            memoCloudSync: syncService,
            purchases: purchases
        )
        controller.onOpenICloudSyncSettings = { [weak controller, self] in
            guard let navigation = controller?.navigationController,
                  navigation.topViewController === controller else { return }
            navigation.pushViewController(self.makeMemoCloudSyncSettingsViewController(), animated: true)
        }
        controller.onOpenUpgrade = { [weak controller, self] in
            guard let navigation = controller?.navigationController,
                  navigation.topViewController === controller else { return }
            navigation.pushViewController(self.makePurchaseNoticeViewController(), animated: true)
        }
        return withBottomAd(controller, placement: .memoList)
    }

    @MainActor private func makeMemoListViewController(
        characterListViewModel: any CharacterSelectable,
        repository: MemoRepository,
        remoteChangesPublisher: AnyPublisher<Void, Never>? = nil,
        memoCloudSync: (any MemoCloudSyncing)? = nil,
        purchases: (any AdRemovalPurchasing)? = nil
    ) -> MemoListViewController {
        let viewModel = MemoViewModel(
            memoRepository: repository,
            remoteChangesPublisher: remoteChangesPublisher
        )
        return MemoListViewController(
            viewModel: viewModel,
            characterListViewModel: characterListViewModel,
            analytics: analytics,
            draftStore: memoDraftStore,
            memoCloudSync: memoCloudSync,
            purchases: purchases
        ) { memo, draft in
            self.makeMemoComposeViewController(
                memoViewModel: viewModel,
                characterListViewModel: characterListViewModel,
                memo: memo,
                draft: draft
            )
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor func makeMemoAutosaveUITestViewController() -> MemoListViewController {
        let characters = DefaultCharacterRepository(manager: supabaseManager, cache: frameDataCache)
        return makeMemoListViewController(
            characterListViewModel: CharacterListViewModel(characterRepository: characters),
            repository: MemoAutosaveUITestRepository()
        )
    }
    #endif

    @MainActor func makeMemoComposeViewController(
        memoViewModel: MemoViewModel,
        characterListViewModel: any CharacterSelectable,
        memo: Memo?,
        draft: MemoDraft?
    ) -> MemoComposeViewController {
        MemoComposeViewController(
            composeViewModel: MemoComposeViewModel(
                memoViewModel: memoViewModel,
                memo: memo,
                analytics: analytics,
                draft: draft,
                draftStore: memoDraftStore
            ),
            characterListViewModel: characterListViewModel,
            analytics: analytics,
            makeCharacterSelectViewController: { self.makeCharacterSelectViewController(viewModel: characterListViewModel)
            }
        )
    }

    @MainActor private func makeCharacterSelectViewController(viewModel: any CharacterSelectable) -> CharacterSelectViewController {
        return CharacterSelectViewController(viewModel: viewModel, layoutMode: preference.fetchLayoutMode(), analytics: analytics)
    }

    @MainActor func makeVersionManager() -> VersionManager {
        VersionManager(manager: supabaseManager, coreData: coreDataManager)
    }
}

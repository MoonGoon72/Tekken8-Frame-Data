import Combine
import UIKit
import XCTest
@testable import TK8

@MainActor
final class MemoCloudSyncUITests: XCTestCase {
    private var purchases: UITestPurchases!
    private var syncService: UITestMemoCloudSyncService!
    private var analytics: RecordingAnalyticsClient!

    override func setUp() async throws {
        purchases = UITestPurchases()
        syncService = UITestMemoCloudSyncService()
        analytics = RecordingAnalyticsClient()
    }

    override func tearDown() async throws {
        analytics = nil
        syncService = nil
        purchases = nil
    }

    func testSettingsDisplaysICloudSyncRowAndPushesManagementScreen() {
        purchases.setEntitlement(.adFree)
        syncService.setState(.idle(lastSyncedAt: Date()))

        let syncVM = MemoCloudSyncSettingsViewModel(
            syncService: syncService,
            purchases: purchases,
            analytics: analytics
        )
        let settings = SettingViewController(
            analytics: analytics,
            purchaseViewModel: SettingsPurchaseViewModel(purchases: purchases),
            memoSyncViewModel: syncVM,
            makeMemoCloudSyncSettings: {
                MemoCloudSyncSettingsViewController(
                    viewModel: syncVM,
                    makePurchaseNotice: {
                        PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: self.purchases)) { _ in }
                    }
                )
            }
        )
        let navigation = UINavigationController(rootViewController: settings)
        settings.loadViewIfNeeded()

        let table = (settings.view as! SettingTableView).tableView
        let cell = settings.tableView(table, cellForRowAt: IndexPath(row: 1, section: 1))
        let content = cell.contentConfiguration as! UIListContentConfiguration
        XCTAssertEqual(content.text, "iCloud memo sync".localized())
        XCTAssertEqual(content.secondaryText, "On".localized())

        settings.tableView(table, didSelectRowAt: IndexPath(row: 1, section: 1))
        XCTAssertTrue(navigation.topViewController is MemoCloudSyncSettingsViewController)
    }

    func testProUserToggleOffAndOnAndSyncNowWithScreenAndToggleAnalytics() async throws {
        purchases.setEntitlement(.adFree)
        syncService.setState(.idle(lastSyncedAt: Date()))

        let viewModel = MemoCloudSyncSettingsViewModel(
            syncService: syncService,
            purchases: purchases,
            analytics: analytics
        )
        let controller = MemoCloudSyncSettingsViewController(
            viewModel: viewModel,
            makePurchaseNotice: {
                PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: self.purchases)) { _ in }
            }
        )
        controller.loadViewIfNeeded()
        controller.viewDidAppear(false)

        XCTAssertTrue(analytics.events.contains(.screenViewed(.memoICloudSettings)))

        let proControls = try XCTUnwrap(descendants(controller.view).first {
            $0.accessibilityIdentifier == "memo_icloud_pro_controls"
        })
        let lockedControls = try XCTUnwrap(descendants(controller.view).first {
            $0.accessibilityIdentifier == "memo_icloud_locked_controls"
        })
        XCTAssertFalse(proControls.isHidden)
        XCTAssertTrue(lockedControls.isHidden)

        let syncSwitch = try XCTUnwrap(descendants(controller.view).first {
            $0.accessibilityIdentifier == "memo_icloud_sync_switch"
        } as? UISwitch)
        let syncNowButton = try XCTUnwrap(descendants(controller.view).first {
            $0.accessibilityIdentifier == "memo_icloud_sync_now"
        } as? UIButton)

        XCTAssertTrue(syncSwitch.isOn)
        XCTAssertTrue(syncNowButton.isEnabled)

        // Toggle OFF stops sync and logs analytics.
        syncSwitch.isOn = false
        syncSwitch.sendActions(for: .valueChanged)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(syncService.toggleHistory, [false])
        XCTAssertFalse(syncNowButton.isEnabled)
        XCTAssertTrue(analytics.events.contains(.memoICloudSyncToggled(enabled: false)))

        // Toggle ON resumes sync and enables Sync Now.
        syncSwitch.isOn = true
        syncSwitch.sendActions(for: .valueChanged)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(syncService.toggleHistory, [false, true])
        XCTAssertTrue(syncNowButton.isEnabled)
        XCTAssertTrue(analytics.events.contains(.memoICloudSyncToggled(enabled: true)))

        // Tap Sync Now triggers manual sync.
        syncNowButton.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(syncService.syncNowCount, 1)
    }

    func testFailureAndAccountStatesShowGuidanceAndLogCoarseFailureAnalytics() async throws {
        let coreData = InMemoryCoreDataManager()
        let suite = "MemoCloudSyncUITests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = UserDefaultsMemoCloudSyncPreferenceStore(manager: UserDefaultsManager(store: defaults))
        let transport = UITestFailingTransport()
        let realService = MemoCloudSyncService(
            purchases: purchases,
            storage: CoreDataMemoSyncStorage(coreDataManager: coreData),
            transport: transport,
            preferences: prefs,
            analytics: analytics,
            startsAutomatically: false
        )
        let viewModel = MemoCloudSyncSettingsViewModel(
            syncService: realService,
            purchases: purchases,
            analytics: analytics
        )

        purchases.setEntitlement(.adFree)

        // Account unavailable (.noAccount)
        transport.status = .noAccount
        await realService.reconcileNow()
        XCTAssertEqual(viewModel.statusTitle, "Not signed in to iCloud".localized())
        XCTAssertTrue(analytics.events.contains(.memoICloudSyncFailed(failureCode: .noAccount)))

        // Quota exceeded
        transport.status = .available
        transport.fetchError = MemoCloudSyncError.failure(.quotaExceeded)
        await realService.reconcileNow()
        XCTAssertEqual(viewModel.statusTitle, "iCloud storage is full".localized())
        XCTAssertTrue(analytics.events.contains(.memoICloudSyncFailed(failureCode: .quotaExceeded)))

        // Offline network error
        transport.fetchError = MemoCloudSyncError.failure(.network)
        await realService.syncNow()
        XCTAssertEqual(viewModel.statusTitle, "Offline — waiting to sync".localized())
        XCTAssertTrue(analytics.events.contains(.memoICloudSyncFailed(failureCode: .network)))
    }

    func testFreeUserLockedSettingsAndMemoMenuUpsellNavigateToTK8ProWithoutPromoBanner() throws {
        purchases.setEntitlement(.notPurchased)
        syncService.setState(.locked)

        let viewModel = MemoCloudSyncSettingsViewModel(
            syncService: syncService,
            purchases: purchases,
            analytics: analytics
        )
        let settingsController = MemoCloudSyncSettingsViewController(
            viewModel: viewModel,
            makePurchaseNotice: {
                PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: self.purchases)) { _ in }
            }
        )
        let settingsNav = UINavigationController(rootViewController: settingsController)
        settingsController.loadViewIfNeeded()

        let proControls = try XCTUnwrap(descendants(settingsController.view).first {
            $0.accessibilityIdentifier == "memo_icloud_pro_controls"
        })
        let lockedControls = try XCTUnwrap(descendants(settingsController.view).first {
            $0.accessibilityIdentifier == "memo_icloud_locked_controls"
        })
        XCTAssertTrue(proControls.isHidden)
        XCTAssertFalse(lockedControls.isHidden)

        let cta = try XCTUnwrap(descendants(settingsController.view).first {
            $0.accessibilityIdentifier == "memo_icloud_upgrade_cta"
        } as? UIButton)
        cta.sendActions(for: .touchUpInside)
        XCTAssertTrue(settingsNav.topViewController is PurchaseNoticeViewController)
        XCTAssertTrue(analytics.events.contains(.memoICloudUpsellTapped(source: .settings)))

        // Memo list ellipsis menu shows locked iCloud sync item while keeping Export/Import free and no promo banner.
        var openedUpgradeCount = 0
        let memoList = MemoListViewController(
            viewModel: MemoViewModel(memoRepository: MockMemoRepository()),
            characterListViewModel: UITestCharacters(),
            analytics: analytics,
            draftStore: MemoDraftStore(),
            memoCloudSync: syncService,
            purchases: purchases,
            onOpenICloudSyncSettings: {},
            onOpenUpgrade: { openedUpgradeCount += 1 },
            makeMemoComposeViewController: { _, _ in fatalError("Unused") }
        )
        memoList.loadViewIfNeeded()
        memoList.setupNavigationBar()

        let moreButton = try XCTUnwrap(memoList.navigationItem.rightBarButtonItems?.first {
            $0.accessibilityIdentifier == "memo.list.more"
        })
        let allActions = flattenedActions(in: try XCTUnwrap(moreButton.menu))
        let titles = allActions.map(\.title)
        XCTAssertTrue(titles.contains("Export All Memos".localized()))
        XCTAssertTrue(titles.contains("Import Memos".localized()))
        XCTAssertTrue(titles.contains("iCloud Memo Sync (TK8 Pro)".localized()))
        XCTAssertNil(descendants(memoList.view).first { $0.accessibilityIdentifier == "ad_removal_notice" })
        XCTAssertEqual(openedUpgradeCount, 0)
    }

    func testPurchasedSummarySaysSyncIsAvailable() {
        let purchases = UITestPurchases()
        purchases.setEntitlement(.adFree)
        let controller = PurchaseNoticeViewController(
            viewModel: SettingsPurchaseViewModel(purchases: purchases),
            contact: { _ in }
        )
        controller.loadViewIfNeeded()

        func labels(in view: UIView) -> [UILabel] {
            view.subviews.compactMap { $0 as? UILabel } + view.subviews.flatMap(labels(in:))
        }
        XCTAssertTrue(labels(in: controller.view).contains {
            $0.text == "Ad removal is active, and iCloud memo sync is available.".localized()
        })
    }

    func testProUserMemoMenuProvidesSyncNowAndSettingsEntry() throws {
        purchases.setEntitlement(.adFree)
        syncService.setState(.idle(lastSyncedAt: Date()))

        let memoList = MemoListViewController(
            viewModel: MemoViewModel(memoRepository: MockMemoRepository()),
            characterListViewModel: UITestCharacters(),
            analytics: analytics,
            draftStore: MemoDraftStore(),
            memoCloudSync: syncService,
            purchases: purchases,
            onOpenICloudSyncSettings: {},
            onOpenUpgrade: {},
            makeMemoComposeViewController: { _, _ in fatalError("Unused") }
        )
        memoList.loadViewIfNeeded()
        memoList.setupNavigationBar()

        let moreButton = try XCTUnwrap(memoList.navigationItem.rightBarButtonItems?.first {
            $0.accessibilityIdentifier == "memo.list.more"
        })
        let allActions = flattenedActions(in: try XCTUnwrap(moreButton.menu))
        let titles = allActions.map(\.title)
        XCTAssertTrue(titles.contains("Sync Now".localized()))
        XCTAssertTrue(titles.contains("iCloud Sync Settings".localized()))
        XCTAssertFalse(titles.contains("iCloud Memo Sync (TK8 Pro)".localized()))
    }

    func testICloudSyncSettingsFitsSmallScreenAndLargestTextInBothThemes() async throws {
        for entitlement: AdRemovalEntitlement in [.adFree, .notPurchased] {
            purchases.setEntitlement(entitlement)
            syncService.setState(entitlement == .adFree ? .idle(lastSyncedAt: Date()) : .locked)

            for style: UIUserInterfaceStyle in [.dark, .light] {
                for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
                    let viewModel = MemoCloudSyncSettingsViewModel(
                        syncService: syncService,
                        purchases: purchases,
                        analytics: analytics
                    )
                    let controller = MemoCloudSyncSettingsViewController(
                        viewModel: viewModel,
                        makePurchaseNotice: {
                            PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: self.purchases)) { _ in }
                        }
                    )
                    let parent = UIViewController()
                    parent.addChild(controller)
                    controller.traitOverrides.preferredContentSizeCategory = category
                    controller.overrideUserInterfaceStyle = style
                    parent.view.addSubview(controller.view)
                    controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
                    controller.didMove(toParent: parent)

                    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
                    window.rootViewController = parent
                    window.makeKeyAndVisible()
                    for _ in 0..<10 { await Task.yield() }
                    controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
                    controller.view.layoutIfNeeded()

                    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UIScrollView }.first)
                    XCTAssertEqual(scroll.contentSize.width, scroll.bounds.width, accuracy: 1)

                    for button in descendants(controller.view).compactMap({ $0 as? UIButton }).filter({ !$0.isHidden && !hasHiddenAncestor($0) }) {
                        guard let label = button.titleLabel else { continue }
                        let required = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                        XCTAssertLessThanOrEqual(required.height, label.bounds.height + 1)
                    }
                    window.isHidden = true
                }
            }
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func hasHiddenAncestor(_ view: UIView) -> Bool {
        var current = view.superview
        while let parent = current {
            if parent.isHidden { return true }
            current = parent.superview
        }
        return false
    }

    private func flattenedActions(in menu: UIMenu) -> [UIAction] {
        menu.children.flatMap { element -> [UIAction] in
            if let action = element as? UIAction {
                return [action]
            }
            if let submenu = element as? UIMenu {
                return flattenedActions(in: submenu)
            }
            return []
        }
    }
}

@MainActor
private final class UITestPurchases: AdRemovalPurchasing {
    private let subject = CurrentValueSubject<AdRemovalPurchaseState, Never>(AdRemovalPurchaseState(entitlement: .notPurchased))
    var state: AdRemovalPurchaseState { subject.value }
    var statePublisher: AnyPublisher<AdRemovalPurchaseState, Never> { subject.eraseToAnyPublisher() }

    func setEntitlement(_ entitlement: AdRemovalEntitlement) {
        var next = subject.value
        next.entitlement = entitlement
        subject.send(next)
    }

    func refresh() async {}
    func loadProduct() async {}
    func purchase() async -> AdRemovalActionResult { .cancelled }
    func restore() async -> AdRemovalActionResult { .noPurchases }
}

@MainActor
private final class UITestMemoCloudSyncService: MemoCloudSyncing {
    private let stateSubject = CurrentValueSubject<MemoCloudSyncState, Never>(.locked)
    private let remoteSubject = PassthroughSubject<Void, Never>()
    var syncState: MemoCloudSyncState { stateSubject.value }
    var syncStatePublisher: AnyPublisher<MemoCloudSyncState, Never> { stateSubject.eraseToAnyPublisher() }
    var remoteChangesPublisher: AnyPublisher<Void, Never> { remoteSubject.eraseToAnyPublisher() }
    private(set) var isUserSyncEnabled = true
    private(set) var toggleHistory: [Bool] = []
    private(set) var syncNowCount = 0

    func setState(_ state: MemoCloudSyncState) {
        stateSubject.send(state)
    }

    func setUserSyncEnabled(_ enabled: Bool) {
        isUserSyncEnabled = enabled
        toggleHistory.append(enabled)
        stateSubject.send(enabled ? .idle(lastSyncedAt: Date()) : .disabled)
    }

    func handleLocalChange(_ change: MemoLocalChange) {}

    func syncNow() async {
        syncNowCount += 1
        stateSubject.send(.idle(lastSyncedAt: Date()))
    }

    func notifyMemosRestored(_ ids: [UUID]) async {}
}

@MainActor
private final class UITestFailingTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?
    var status: MemoCloudAccountStatus = .available
    var fetchError: Error?

    func accountStatus() async -> MemoCloudAccountStatus { status }
    func start(stateSerialization: Data?) async {}
    func stop() async {}
    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {}
    func fetchChanges() async throws {
        if let fetchError { throw fetchError }
    }
    func sendChanges() async throws {}
}

@MainActor
private final class UITestCharacters: CharacterSelectable {
    var filteredCharacters: [Character] = []
    var characterImages: [String: UIImage] = [:]
    var filteredCharactersPublisher: AnyPublisher<[Character], Never> { Just([]).eraseToAnyPublisher() }
    var characterImagesPublisher: AnyPublisher<[String: UIImage], Never> { Just([:]).eraseToAnyPublisher() }
    func filter(by keyword: String) {}
    func resetFilter() {}
    func loadImage(for character: Character) {}
    func image(for key: String) -> UIImage? { nil }
}

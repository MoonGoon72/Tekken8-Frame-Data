import Combine
import Foundation
import UIKit
import XCTest
@testable import TK8

@MainActor
final class MemoRecoverySnapshotTests: XCTestCase {
    private var tempDirectory: URL!
    private var coreData: InMemoryCoreDataManager!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var preferences: UserDefaultsMemoCloudSyncPreferenceStore!
    private var purchases: SnapshotTestPurchases!
    private var transport: SnapshotTestTransport!
    private var storage: CoreDataMemoSyncStorage!
    private var analytics: RecordingAnalyticsClient!

    override func setUp() async throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoRecoverySnapshotTests-\(UUID().uuidString)", isDirectory: true)
        coreData = InMemoryCoreDataManager()
        suiteName = "MemoRecoverySnapshotTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = UserDefaultsMemoCloudSyncPreferenceStore(manager: UserDefaultsManager(store: defaults))
        purchases = SnapshotTestPurchases()
        transport = SnapshotTestTransport()
        storage = CoreDataMemoSyncStorage(coreDataManager: coreData)
        analytics = RecordingAnalyticsClient()
    }

    override func tearDown() async throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        analytics = nil
        storage = nil
        transport = nil
        purchases = nil
        preferences = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        coreData = nil
        tempDirectory = nil
    }

    func testAutoSnapshotsBeforeInitialSyncAndBeforeRemoteOverwriteAndDeleteWithoutCloudUpload() async throws {
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)
        let service = MemoCloudSyncService(
            purchases: purchases,
            storage: storage,
            transport: transport,
            preferences: preferences,
            snapshotStore: store,
            analytics: analytics,
            startsAutomatically: false
        )

        let localMemoID = UUID()
        let secondMemoID = UUID()
        let initialTime = Date(timeIntervalSince1970: 1_700_000_100)
        try storage.upsertRemotePayload(SyncedMemoPayload(
            id: localMemoID,
            characterName: "Jin",
            title: "Original Jin",
            body: "Original Jin\nBefore first sync",
            isPinned: false,
            updatedAt: initialTime,
            pinUpdatedAt: initialTime,
            cloudSystemFields: nil
        ))
        try storage.upsertRemotePayload(SyncedMemoPayload(
            id: secondMemoID,
            characterName: "Kazuya",
            title: "Keep Or Delete",
            body: "Keep Or Delete\nSecond local memo",
            isPinned: true,
            updatedAt: initialTime,
            pinUpdatedAt: initialTime,
            cloudSystemFields: nil
        ))

        // 1. Before initial sync: one .beforeInitialSync snapshot is created and not uploaded to CloudKit.
        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        let afterInitial = try store.listSnapshots()
        XCTAssertEqual(afterInitial.count, 1)
        XCTAssertEqual(afterInitial[0].reason, .beforeInitialSync)
        XCTAssertEqual(afterInitial[0].memoCount, 2)
        XCTAssertEqual(Set(try store.loadMemos(for: afterInitial[0].id).map(\.id)), [localMemoID, secondMemoID])

        // Directory is excluded from iCloud device backup; CloudKit only holds actual memos.
        let resourceValues = try tempDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(resourceValues.isExcludedFromBackup, true)
        XCTAssertEqual(Set(transport.cloudRecords.keys), [localMemoID, secondMemoID])

        // 2. Purely additive remote memo must NOT create a .beforeRemoteChange snapshot.
        let brandNewRemoteID = UUID()
        transport.pendingRemoteRecords = [
            SyncedMemoPayload(
                id: brandNewRemoteID,
                characterName: "Nina",
                title: "Remote New",
                body: "Remote New\nAdditive only",
                isPinned: false,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_200),
                pinUpdatedAt: Date(timeIntervalSince1970: 1_700_000_200),
                cloudSystemFields: Data("tag-new".utf8)
            )
        ]
        await service.syncNow()
        XCTAssertEqual(try store.listSnapshots().count, 1)

        // 3. Remote overwrite of an existing local memo creates a .beforeRemoteChange snapshot preserving pre-overwrite local content.
        transport.pendingRemoteRecords = [
            SyncedMemoPayload(
                id: localMemoID,
                characterName: "Jin",
                title: "Overwritten Jin",
                body: "Overwritten Jin\nFrom iPad",
                isPinned: false,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
                pinUpdatedAt: Date(timeIntervalSince1970: 1_700_000_300),
                cloudSystemFields: Data("tag-v2".utf8)
            )
        ]
        await service.syncNow()

        let afterOverwrite = try store.listSnapshots()
        XCTAssertEqual(afterOverwrite.count, 2)
        let overwriteSnapshot = afterOverwrite[0]
        XCTAssertEqual(overwriteSnapshot.reason, .beforeRemoteChange)
        let overwriteSnapshotMemos = try store.loadMemos(for: overwriteSnapshot.id)
        XCTAssertEqual(overwriteSnapshotMemos.first(where: { $0.id == localMemoID })?.title, "Original Jin")
        XCTAssertEqual(try storage.fetchPayload(id: localMemoID)?.title, "Overwritten Jin")

        // 4. Remote deletion of an existing local memo creates a .beforeRemoteChange snapshot preserving the deleted memo.
        transport.pendingRemoteDeletions = [secondMemoID]
        await service.syncNow()

        let afterDelete = try store.listSnapshots()
        XCTAssertEqual(afterDelete.count, 3)
        let deleteSnapshot = afterDelete[0]
        XCTAssertEqual(deleteSnapshot.reason, .beforeRemoteChange)
        let deleteSnapshotMemos = try store.loadMemos(for: deleteSnapshot.id)
        XCTAssertTrue(deleteSnapshotMemos.contains(where: { $0.id == secondMemoID && $0.title == "Keep Or Delete" }))
        XCTAssertNil(try storage.fetchPayload(id: secondMemoID))

        // CloudKit still only tracks real Memo records — never snapshots.
        XCTAssertFalse(transport.cloudRecords.keys.contains(afterInitial[0].id))
        XCTAssertFalse(transport.cloudRecords.keys.contains(overwriteSnapshot.id))
        XCTAssertFalse(transport.cloudRecords.keys.contains(deleteSnapshot.id))
    }

    func testSnapshotPruningRemovesOlderThan30DaysAndExceeding20Snapshots() throws {
        let baseNow = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = baseNow
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory, now: { currentTime })
        let sampleMemo = Memo(
            id: UUID(),
            characterName: "Jin",
            title: "Sample",
            body: "Sample\nBody",
            isPinned: false,
            updatedAt: baseNow
        )

        // Save 2 expired snapshots (> 30 days old relative to baseNow)
        let expired1 = try store.saveSnapshot(
            memos: [sampleMemo],
            reason: .beforeRemoteChange,
            createdAt: baseNow.addingTimeInterval(-31 * 86_400)
        )
        XCTAssertNil(expired1)

        // Save 25 recent snapshots within the 30-day window
        var savedIDs: [UUID] = []
        for index in 0..<25 {
            let timestamp = baseNow.addingTimeInterval(TimeInterval(-25 + index) * 60)
            let summary = try XCTUnwrap(store.saveSnapshot(
                memos: [sampleMemo],
                reason: .beforeRemoteChange,
                createdAt: timestamp
            ))
            savedIDs.append(summary.id)
        }

        let listed = try store.listSnapshots()
        XCTAssertEqual(listed.count, FileMemoRecoverySnapshotStore.maxSnapshotCount)
        XCTAssertEqual(listed.count, 20)
        // Newest 20 remain, oldest 5 pruned
        let expectedRetained = Set(savedIDs.suffix(20))
        XCTAssertEqual(Set(listed.map(\.id)), expectedRetained)

        // Disk files match retained snapshots (old .tk8memos files removed)
        let filesOnDisk = try FileManager.default.contentsOfDirectory(at: tempDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == MemoBackupDocument.fileExtension }
        XCTAssertEqual(filesOnDisk.count, 20)

        // Advance clock by 31 days -> all snapshots expire and are pruned
        currentTime = baseNow.addingTimeInterval(31 * 86_400)
        let afterExpiry = try store.listSnapshots()
        XCTAssertTrue(afterExpiry.isEmpty)
        let filesAfterExpiry = try FileManager.default.contentsOfDirectory(at: tempDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == MemoBackupDocument.fileExtension }
        XCTAssertTrue(filesAfterExpiry.isEmpty)
    }

    func testRestoreAdvancesBothRevisionsWhenClockMovesBackwards() throws {
        let repository = DefaultMemoRepository(coreDataManager: coreData)
        let memo = try repository.save(character: "Jin", title: "Title", body: "Body", isPinned: true)
        let earlier = memo.updatedAt.addingTimeInterval(-10)
        try repository.restore(memos: [memo], restoredAt: earlier)
        let restored = try XCTUnwrap(storage.fetchPayload(id: memo.id))
        XCTAssertGreaterThan(restored.updatedAt, memo.updatedAt)
        XCTAssertEqual(restored.pinUpdatedAt, restored.updatedAt)
    }

    func testSingleAndFullMergeRestorePreserveNewerMemosBumpUpdatedAtCreateBeforeRestoreSnapshotSyncAndLogAnalytics() async throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)
        let t4 = Date(timeIntervalSince1970: 1_700_000_400)
        let t5 = Date(timeIntervalSince1970: 1_700_000_500)

        var clock = t4
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory, now: { clock })
        let service = MemoCloudSyncService(
            purchases: purchases,
            storage: storage,
            transport: transport,
            preferences: preferences,
            snapshotStore: store,
            analytics: analytics,
            startsAutomatically: false
        )
        let repository = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memoViewModel = MemoViewModel(
            memoRepository: repository,
            remoteChangesPublisher: service.remoteChangesPublisher
        )

        let memoAID = UUID()
        let memoBID = UUID()
        let memoCID = UUID()

        // Snapshot S1 contains MemoA_v1 (pinned) and MemoB_deleted
        let memoAv1 = Memo(id: memoAID, characterName: "Jin", title: "Memo A v1", body: "Memo A v1\nOld content", isPinned: true, updatedAt: t1)
        let memoB = Memo(id: memoBID, characterName: "Kazuya", title: "Memo B", body: "Memo B\nDeleted later", isPinned: false, updatedAt: t1)
        let snapshotS1 = try XCTUnwrap(store.saveSnapshot(memos: [memoAv1, memoB], reason: .beforeRemoteChange, createdAt: t1))

        // Current Core Data state has MemoA_v2 (overwritten, unpinned, with cloudSystemFields) + MemoC_newer (created after S1); MemoB is gone.
        let existingTag = Data("existing-change-tag".utf8)
        try storage.upsertRemotePayload(SyncedMemoPayload(
            id: memoAID,
            characterName: "Jin",
            title: "Memo A v2",
            body: "Memo A v2\nNewer overwritten",
            isPinned: false,
            updatedAt: t2,
            pinUpdatedAt: t2,
            cloudSystemFields: existingTag
        ))
        try storage.upsertRemotePayload(SyncedMemoPayload(
            id: memoCID,
            characterName: "common",
            title: "Memo C Newer",
            body: "Memo C Newer\nCreated after snapshot",
            isPinned: false,
            updatedAt: t3,
            pinUpdatedAt: t3,
            cloudSystemFields: nil
        ))

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        try memoViewModel.fetch()
        XCTAssertEqual(Set(memoViewModel.memos.map(\.id)), [memoAID, memoCID])

        // Single restore of MemoA_v1 at t4
        let detailVM = MemoRecoverySnapshotDetailViewModel(
            snapshot: snapshotS1,
            snapshotStore: store,
            memoRepository: repository,
            syncService: service,
            analytics: analytics,
            now: { clock }
        )
        detailVM.loadMemos()
        XCTAssertEqual(detailVM.memos.count, 2)

        let singleResult = await detailVM.restoreSingle(memoAv1)
        XCTAssertEqual(singleResult, .restored(count: 1))

        // Verify .beforeRestore snapshot was saved containing [MemoA_v2, MemoC_newer]
        let snapshotsAfterSingle = try store.listSnapshots()
        let beforeRestore1 = try XCTUnwrap(snapshotsAfterSingle.first { $0.reason == .beforeRestore })
        let preRestoreMemos = try store.loadMemos(for: beforeRestore1.id)
        XCTAssertEqual(preRestoreMemos.first(where: { $0.id == memoAID })?.title, "Memo A v2")
        XCTAssertTrue(preRestoreMemos.contains(where: { $0.id == memoCID }))

        // Verify MemoA restored with updatedAt == t4, pin restored, cloudSystemFields preserved; MemoC untouched; MemoB not restored.
        let restoredPayloadA = try XCTUnwrap(storage.fetchPayload(id: memoAID))
        XCTAssertEqual(restoredPayloadA.title, "Memo A v1")
        XCTAssertTrue(restoredPayloadA.isPinned)
        XCTAssertEqual(restoredPayloadA.updatedAt, t4)
        XCTAssertEqual(restoredPayloadA.pinUpdatedAt, t4)
        XCTAssertEqual(restoredPayloadA.cloudSystemFields, existingTag)
        XCTAssertEqual(try storage.fetchPayload(id: memoCID)?.title, "Memo C Newer")
        XCTAssertNil(try storage.fetchPayload(id: memoBID))

        // Verify MemoViewModel refreshed and CloudKit received updated MemoA at t4
        XCTAssertEqual(memoViewModel.memos.first(where: { $0.id == memoAID })?.title, "Memo A v1")
        XCTAssertEqual(transport.cloudRecords[memoAID]?.title, "Memo A v1")
        XCTAssertEqual(transport.cloudRecords[memoAID]?.updatedAt, t4)
        XCTAssertTrue(analytics.events.contains(.memoSnapshotRestored(scope: .single)))

        // Full merge-restore from S1 at t5
        clock = t5
        let allResult = await detailVM.restoreAll()
        XCTAssertEqual(allResult, .restored(count: 2))

        // Verify both MemoA and MemoB restored with updatedAt == t5, while MemoC_newer is still preserved!
        let allLocal = try repository.fetchMemos()
        XCTAssertEqual(Set(allLocal.map(\.id)), [memoAID, memoBID, memoCID])
        XCTAssertEqual(allLocal.first(where: { $0.id == memoAID })?.updatedAt, t5)
        XCTAssertEqual(allLocal.first(where: { $0.id == memoBID })?.title, "Memo B")
        XCTAssertEqual(allLocal.first(where: { $0.id == memoBID })?.updatedAt, t5)
        XCTAssertEqual(allLocal.first(where: { $0.id == memoCID })?.updatedAt, t3)

        // Verify CloudKit received both restored memos and analytics logged .all
        XCTAssertEqual(transport.cloudRecords[memoAID]?.updatedAt, t5)
        XCTAssertEqual(transport.cloudRecords[memoBID]?.title, "Memo B")
        XCTAssertEqual(transport.cloudRecords[memoBID]?.updatedAt, t5)
        XCTAssertTrue(analytics.events.contains(.memoSnapshotRestored(scope: .all)))
    }

    func testRestoreFailureDoesNotLogRestoredAnalyticsOrCorruptLocalMemos() async throws {
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)
        let memo = Memo(id: UUID(), characterName: "Jin", title: "Old", body: "Old\nBody", isPinned: false, updatedAt: Date())
        let snapshot = try XCTUnwrap(store.saveSnapshot(memos: [memo], reason: .beforeInitialSync))

        let failingRepo = MockMemoRepository()
        failingRepo.memos = [
            Memo(id: memo.id, characterName: "Jin", title: "Current", body: "Current\nSafe", isPinned: false, updatedAt: Date())
        ]
        failingRepo.saveError = NSError(domain: "SnapshotTest", code: 42)

        let detailVM = MemoRecoverySnapshotDetailViewModel(
            snapshot: snapshot,
            snapshotStore: store,
            memoRepository: failingRepo,
            syncService: nil,
            analytics: analytics
        )
        detailVM.loadMemos()

        let result = await detailVM.restoreAll()
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(failingRepo.memos.first?.title, "Current")
        XCTAssertFalse(analytics.events.contains(where: { $0.name == "memo_snapshot_restored" }))
    }

    func testRecoveryPointsScreensNavigationPreviewAnalyticsAndSmallScreenDynamicTypeLayout() async throws {
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)
        let repository = MockMemoRepository()

        // 1. Empty state check + navigation from MemoCloudSyncSettingsViewController
        purchases.setEntitlement(.adFree)
        let service = MemoCloudSyncService(
            purchases: purchases,
            storage: storage,
            transport: transport,
            preferences: preferences,
            snapshotStore: store,
            analytics: analytics,
            startsAutomatically: false
        )
        let syncSettingsVM = MemoCloudSyncSettingsViewModel(
            syncService: service,
            purchases: purchases,
            analytics: analytics
        )
        let listVM = MemoRecoverySnapshotListViewModel(snapshotStore: store, analytics: analytics)
        let listVC = MemoRecoverySnapshotListViewController(viewModel: listVM) { snapshot in
            let detailVM = MemoRecoverySnapshotDetailViewModel(
                snapshot: snapshot,
                snapshotStore: store,
                memoRepository: repository,
                syncService: service,
                analytics: self.analytics
            )
            return MemoRecoverySnapshotDetailViewController(viewModel: detailVM)
        }
        let settingsVC = MemoCloudSyncSettingsViewController(
            viewModel: syncSettingsVM,
            makePurchaseNotice: {
                PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: self.purchases)) { _ in }
            },
            makeRecoverySnapshots: { listVC }
        )
        let navigation = UINavigationController(rootViewController: settingsVC)
        settingsVC.loadViewIfNeeded()

        let recoveryButton = try XCTUnwrap(descendants(settingsVC.view).first {
            $0.accessibilityIdentifier == "memo_icloud_recovery_points"
        } as? UIButton)
        XCTAssertFalse(recoveryButton.isHidden)
        recoveryButton.sendActions(for: .touchUpInside)
        XCTAssertTrue(navigation.topViewController === listVC)

        listVC.loadViewIfNeeded()
        listVC.viewDidAppear(false)
        XCTAssertTrue(analytics.events.contains(.screenViewed(.memoRecoverySnapshots)))
        XCTAssertEqual(listVC.numberOfSections(in: listVC.tableView), 0)
        XCTAssertFalse(try XCTUnwrap(listVC.tableView.backgroundView).isHidden)

        // 2. Add snapshot, reload list, verify row content and push to detail preview
        let now = Date()
        let sampleMemos = [
            Memo(id: UUID(), characterName: "common", title: "General Matchup", body: "General Matchup\nSidestep right", isPinned: true, updatedAt: now.addingTimeInterval(-120)),
            Memo(id: UUID(), characterName: "Jin", title: "Jin Punish", body: "Jin Punish\n10f 2,4", isPinned: false, updatedAt: now.addingTimeInterval(-240))
        ]
        _ = try store.saveSnapshot(memos: sampleMemos, reason: .beforeRemoteChange, createdAt: now)
        listVC.viewWillAppear(false)

        XCTAssertEqual(listVC.numberOfSections(in: listVC.tableView), 1)
        XCTAssertEqual(listVC.tableView(listVC.tableView, numberOfRowsInSection: 0), 1)
        let snapshotCell = listVC.tableView(listVC.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let snapshotContent = try XCTUnwrap(snapshotCell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertTrue(try XCTUnwrap(snapshotContent.secondaryText).contains("Before iCloud sync update".localized()))
        XCTAssertTrue(try XCTUnwrap(snapshotContent.secondaryText).contains(String(format: "%d memos".localized(), 2)))

        listVC.tableView(listVC.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        let detailVC = try XCTUnwrap(navigation.topViewController as? MemoRecoverySnapshotDetailViewController)
        detailVC.loadViewIfNeeded()

        XCTAssertEqual(detailVC.tableView(detailVC.tableView, numberOfRowsInSection: 0), 2)
        XCTAssertEqual(detailVC.tableView(detailVC.tableView, numberOfRowsInSection: 1), 2)

        let restoreAllCell = detailVC.tableView(detailVC.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(restoreAllCell.accessibilityIdentifier, "memo_recovery_restore_all")

        let firstMemoCell = detailVC.tableView(detailVC.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
        let firstMemoContent = try XCTUnwrap(firstMemoCell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertEqual(firstMemoContent.text, "General Matchup")
        XCTAssertTrue(try XCTUnwrap(firstMemoContent.secondaryText).contains("General".localized()))

        // 3. Layout check at 320x568 in Dark/Light & Large/XXXL across all three screens
        let snapshot = try XCTUnwrap(store.listSnapshots().first)
        for style: UIUserInterfaceStyle in [.dark, .light] {
            for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
                let controllers: [UIViewController] = [
                    MemoCloudSyncSettingsViewController(
                        viewModel: syncSettingsVM,
                        makePurchaseNotice: {
                            PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: self.purchases)) { _ in }
                        },
                        makeRecoverySnapshots: { UIViewController() }
                    ),
                    MemoRecoverySnapshotListViewController(viewModel: MemoRecoverySnapshotListViewModel(snapshotStore: store, analytics: analytics)) { _ in
                        fatalError("Unused")
                    },
                    MemoRecoverySnapshotDetailViewController(viewModel: MemoRecoverySnapshotDetailViewModel(
                        snapshot: snapshot,
                        snapshotStore: store,
                        memoRepository: repository,
                        syncService: service,
                        analytics: analytics
                    ))
                ]
                for controller in controllers {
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
                    for _ in 0..<6 { await Task.yield() }
                    controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
                    controller.view.layoutIfNeeded()

                    if let scroll = controller.view.subviews.compactMap({ $0 as? UIScrollView }).first {
                        XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                    }
                    window.isHidden = true
                }
            }
        }
    }

    func testStartupPrunesExpiredFilesBeforeStartingSyncAndSkipsTestHost() throws {
        let baseline = Date().addingTimeInterval(-31 * 86_400)
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory, now: { baseline })
        let memo = Memo(id: UUID(), characterName: "Jin", title: "Old", body: "Old", isPinned: false, updatedAt: baseline)
        let snapshot = try XCTUnwrap(store.saveSnapshot(memos: [memo], reason: .beforeInitialSync))
        let file = tempDirectory.appendingPathComponent(snapshot.fileName)
        let liveClockStore = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)

        DIContainer.startCloudSyncIfNeeded(isTestHost: true, snapshotStore: liveClockStore) {
            XCTFail("The XCTest host must skip startup work")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        var started = false
        DIContainer.startCloudSyncIfNeeded(isTestHost: false, snapshotStore: liveClockStore) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            started = true
        }
        XCTAssertTrue(started)
    }

    func testCorruptIndexNeverOverwritesIndexOrRemovesBackupFiles() throws {
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)
        let memo = Memo(id: UUID(), characterName: "Jin", title: "Preserve", body: "Preserve", isPinned: false, updatedAt: Date())
        let snapshot = try XCTUnwrap(store.saveSnapshot(memos: [memo], reason: .beforeInitialSync))
        let backup = tempDirectory.appendingPathComponent(snapshot.fileName)
        let originalBackup = try Data(contentsOf: backup)
        let index = tempDirectory.appendingPathComponent("index.json")
        let corruptIndex = Data("{incomplete".utf8)
        try corruptIndex.write(to: index)

        XCTAssertThrowsError(try store.listSnapshots())
        XCTAssertThrowsError(try store.loadMemos(for: snapshot.id))
        XCTAssertThrowsError(try store.saveSnapshot(memos: [memo], reason: .beforeRestore))
        XCTAssertThrowsError(try store.prune())
        XCTAssertEqual(try Data(contentsOf: index), corruptIndex)
        XCTAssertEqual(try Data(contentsOf: backup), originalBackup)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)),
                       [snapshot.fileName, "index.json"])
    }

    func testCorruptIndexShowsLoadErrorAndRetryRecoversSnapshotList() throws {
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)
        let memo = Memo(id: UUID(), characterName: "Jin", title: "Recovery", body: "Recovery",
                        isPinned: false, updatedAt: Date())
        let snapshot = try XCTUnwrap(store.saveSnapshot(memos: [memo], reason: .beforeInitialSync))
        let index = tempDirectory.appendingPathComponent("index.json")
        let originalIndex = try Data(contentsOf: index)
        try Data("{incomplete".utf8).write(to: index)
        let viewModel = MemoRecoverySnapshotListViewModel(snapshotStore: store, analytics: analytics)
        let controller = MemoRecoverySnapshotListViewController(viewModel: viewModel) { _ in
            fatalError("Unexpected snapshot selection")
        }
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        controller.traitOverrides.userInterfaceStyle = .dark
        controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        controller.view.layoutIfNeeded()

        XCTAssertTrue(viewModel.loadFailed)
        XCTAssertTrue(viewModel.snapshots.isEmpty)
        XCTAssertEqual(controller.tableView.backgroundView?.accessibilityIdentifier, "memo_recovery_error_state")
        XCTAssertFalse(controller.tableView.isScrollEnabled)
        XCTAssertFalse(descendants(controller.view).contains { $0.accessibilityIdentifier == "memo_recovery_empty_state" })
        let retry = try XCTUnwrap(descendants(controller.view).first {
            $0.accessibilityIdentifier == "memo_recovery_retry_button"
        } as? UIButton)
        XCTAssertGreaterThanOrEqual(retry.bounds.height, 44)

        try originalIndex.write(to: index, options: .atomic)
        retry.sendActions(for: .touchUpInside)

        XCTAssertFalse(viewModel.loadFailed)
        XCTAssertEqual(viewModel.snapshots.map(\.id), [snapshot.id])
        XCTAssertNil(controller.tableView.backgroundView)
        XCTAssertTrue(controller.tableView.isScrollEnabled)
        XCTAssertEqual(controller.tableView(controller.tableView, numberOfRowsInSection: 0), 1)
    }

    func testSnapshotDirectorySetsBackupExclusionResourceValue() throws {
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory)
        let memo = Memo(id: UUID(), characterName: "Jin", title: "Recovery", body: "Recovery",
                        isPinned: false, updatedAt: Date())

        XCTAssertNotNil(try store.saveSnapshot(memos: [memo], reason: .beforeInitialSync))

        let directory = URL(fileURLWithPath: tempDirectory.path, isDirectory: true)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testSnapshotSavePropagatesBackupExclusionFailureBeforeWritingFiles() throws {
        let expected = CocoaError(.fileWriteNoPermission)
        let store = FileMemoRecoverySnapshotStore(directoryURL: tempDirectory, setDirectoryResourceValues: { _, values in
            XCTAssertEqual(values.isExcludedFromBackup, true)
            throw expected
        })
        let memo = Memo(id: UUID(), characterName: "Jin", title: "Recovery", body: "Recovery",
                        isPinned: false, updatedAt: Date())

        XCTAssertThrowsError(try store.saveSnapshot(memos: [memo], reason: .beforeInitialSync)) { error in
            XCTAssertEqual(error as? CocoaError, expected)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path).isEmpty)
    }

    func testRestoreRequiresPersistedBeforeRestoreSnapshot() async throws {
        let repository = MockMemoRepository()
        let current = try repository.save(character: "Jin", title: "Current", body: "Current", isPinned: false)
        var earlier = current
        earlier.title = "Earlier"
        let store = SnapshotStoreRefusingNewSnapshots(memo: earlier)
        let viewModel = MemoRecoverySnapshotDetailViewModel(
            snapshot: store.snapshot,
            snapshotStore: store,
            memoRepository: repository,
            syncService: nil,
            analytics: analytics
        )
        viewModel.loadMemos()

        let result = await viewModel.restoreAll()

        XCTAssertEqual(result, .failed)
        XCTAssertEqual(repository.memos, [current])
        XCTAssertEqual(store.attemptedReasons, [.beforeRestore])
        XCTAssertFalse(analytics.events.contains(.memoSnapshotRestored(scope: .all)))
    }

    func testRestoreResultPresentsAfterConfirmationDismissal() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Jin", title: "Current", body: "Current", isPinned: false)
        let store = SnapshotStoreRefusingNewSnapshots(memo: memo)
        let viewModel = MemoRecoverySnapshotDetailViewModel(
            snapshot: store.snapshot,
            snapshotStore: store,
            memoRepository: repository,
            syncService: nil,
            analytics: analytics
        )
        let controller = MemoRecoverySnapshotDetailViewController(viewModel: viewModel)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let confirmation = UIAlertController(title: "Restore all memos?".localized(), message: nil, preferredStyle: .alert)
        confirmation.addAction(UIAlertAction(title: "Restore".localized(), style: .default))
        await withCheckedContinuation { continuation in
            controller.present(confirmation, animated: false) { continuation.resume() }
        }
        confirmation.dismiss(animated: true)

        controller.presentRestoreResult(.failed)

        let resultPresented = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                (controller.presentedViewController as? UIAlertController)?.title == "Restore failed".localized()
            }
        }, evaluatedWith: nil)
        await fulfillment(of: [resultPresented], timeout: 3)
        let result = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
        XCTAssertFalse(result === confirmation)
        XCTAssertNil(result.presentedViewController)
    }

    func testRestoreResultWaitsForUnrelatedModalToDismiss() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Jin", title: "Current", body: "Current", isPinned: false)
        let store = SnapshotStoreRefusingNewSnapshots(memo: memo)
        let viewModel = MemoRecoverySnapshotDetailViewModel(
            snapshot: store.snapshot,
            snapshotStore: store,
            memoRepository: repository,
            syncService: nil,
            analytics: analytics
        )
        let controller = MemoRecoverySnapshotDetailViewController(viewModel: viewModel)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let modal = UIViewController()
        modal.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in
            controller.present(modal, animated: false) { continuation.resume() }
        }

        controller.presentRestoreResult(.failed)

        XCTAssertTrue(controller.presentedViewController === modal)
        XCTAssertFalse(modal.isBeingDismissed)
        guard !modal.isBeingDismissed, controller.presentedViewController === modal else { return }

        await withCheckedContinuation { continuation in
            modal.dismiss(animated: false) { continuation.resume() }
        }

        let resultPresented = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                (controller.presentedViewController as? UIAlertController)?.title == "Restore failed".localized()
            }
        }, evaluatedWith: nil)
        await fulfillment(of: [resultPresented], timeout: 3)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}

@MainActor
private final class SnapshotTestPurchases: AdRemovalPurchasing {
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
private final class SnapshotTestTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?
    var cloudRecords: [UUID: SyncedMemoPayload] = [:]
    var pendingRemoteRecords: [SyncedMemoPayload] = []
    var pendingRemoteDeletions: [UUID] = []
    private var scheduledChanges: [MemoCloudRecordChange] = []

    func accountStatus() async -> MemoCloudAccountStatus { .available }
    func start(stateSerialization: Data?) async {}
    func stop() async { scheduledChanges.removeAll() }

    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {
        scheduledChanges.append(contentsOf: changes)
    }

    func fetchChanges() async throws {
        let records = pendingRemoteRecords
        let deletions = pendingRemoteDeletions
        pendingRemoteRecords.removeAll()
        pendingRemoteDeletions.removeAll()
        if !records.isEmpty {
            await delegate?.transport(self, didReceive: .fetchedRecords(records))
        }
        if !deletions.isEmpty {
            await delegate?.transport(self, didReceive: .fetchedDeletions(deletions))
        }
    }

    func sendChanges() async throws {
        let changes = scheduledChanges
        scheduledChanges.removeAll()
        var saved: [SyncedMemoPayload] = []
        var deleted: [UUID] = []

        for change in changes {
            switch change {
            case .save(let id):
                if var payload = delegate?.transport(self, payloadForSaving: id) {
                    payload.cloudSystemFields = payload.cloudSystemFields ?? Data("tag-\(id.uuidString)".utf8)
                    cloudRecords[id] = payload
                    saved.append(payload)
                }
            case .delete(let id):
                cloudRecords.removeValue(forKey: id)
                deleted.append(id)
            }
        }

        if !saved.isEmpty {
            await delegate?.transport(self, didReceive: .savedRecords(saved))
        }
        if !deleted.isEmpty {
            await delegate?.transport(self, didReceive: .deletedRecords(deleted))
        }
    }
}

private final class SnapshotStoreRefusingNewSnapshots: MemoRecoverySnapshotStoring {
    let snapshot: MemoRecoverySnapshotSummary
    let memo: Memo
    private(set) var attemptedReasons: [MemoRecoverySnapshotReason] = []

    init(memo: Memo) {
        self.memo = memo
        snapshot = .init(id: UUID(), createdAt: Date(), reason: .beforeInitialSync, memoCount: 1, fileName: "test")
    }

    func saveSnapshot(memos: [Memo], reason: MemoRecoverySnapshotReason, createdAt: Date?) throws -> MemoRecoverySnapshotSummary? {
        attemptedReasons.append(reason)
        return nil
    }

    func listSnapshots() throws -> [MemoRecoverySnapshotSummary] { [snapshot] }
    func loadMemos(for snapshotID: UUID) throws -> [Memo] { [memo] }
    func prune(now: Date) throws {}
}

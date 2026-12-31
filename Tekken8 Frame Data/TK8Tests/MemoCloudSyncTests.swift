import CloudKit
import Combine
import Foundation
import UIKit
import XCTest
@testable import TK8

@MainActor
final class MemoCloudSyncTests: XCTestCase {
    private var coreData: InMemoryCoreDataManager!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var preferences: UserDefaultsMemoCloudSyncPreferenceStore!
    private var purchases: SyncTestPurchases!
    private var transport: FakeMemoCloudSyncTransport!
    private var storage: CoreDataMemoSyncStorage!
    private var service: MemoCloudSyncService!

    override func setUp() async throws {
        coreData = InMemoryCoreDataManager()
        suiteName = "MemoCloudSyncTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = UserDefaultsMemoCloudSyncPreferenceStore(manager: UserDefaultsManager(store: defaults))
        purchases = SyncTestPurchases()
        transport = FakeMemoCloudSyncTransport()
        storage = CoreDataMemoSyncStorage(coreDataManager: coreData)
        service = MemoCloudSyncService(
            purchases: purchases,
            storage: storage,
            transport: transport,
            preferences: preferences,
            startsAutomatically: false
        )
    }

    override func tearDown() async throws {
        service = nil
        storage = nil
        transport = nil
        purchases = nil
        preferences = nil
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        coreData = nil
    }

    func testEntitlementGatingStartsOnAdFreeAndStopsSafelyOnRefundOrUnknown() async throws {
        let localRepo = DefaultMemoRepository(coreDataManager: coreData)
        let saved = try localRepo.save(character: "Jin", title: "Local Note", body: "Local Note\nKeep me safe", isPinned: false)

        for entitlement: AdRemovalEntitlement in [.checking, .unknown, .notPurchased] {
            purchases.setEntitlement(entitlement)
            await service.reconcileNow()
            XCTAssertEqual(service.syncState, .locked)
            XCTAssertEqual(transport.startCount, 0)
        }

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        XCTAssertEqual(transport.startCount, 1)
        XCTAssertTrue(service.isUserSyncEnabled)
        if case .idle(let lastSyncedAt) = service.syncState {
            XCTAssertNotNil(lastSyncedAt)
        } else {
            XCTFail("Expected idle state after initial sync, got \(service.syncState)")
        }
        XCTAssertEqual(transport.cloudRecords[saved.id]?.title, "Local Note")

        // Refund revocation stops sync without deleting local or cloud memos.
        purchases.setEntitlement(.notPurchased)
        await service.reconcileNow()
        XCTAssertEqual(transport.stopCount, 1)
        XCTAssertEqual(service.syncState, .locked)
        XCTAssertEqual(try localRepo.fetchMemos().map(\.id), [saved.id])
        XCTAssertEqual(transport.cloudRecords[saved.id]?.id, saved.id)
        XCTAssertTrue(transport.deletedRecordIDs.isEmpty)

        // Verification uncertainty also stays safely locked without deleting data.
        purchases.setEntitlement(.unknown)
        await service.reconcileNow()
        XCTAssertEqual(service.syncState, .locked)
        XCTAssertEqual(try localRepo.fetchMemos().map(\.id), [saved.id])
        XCTAssertEqual(transport.cloudRecords[saved.id]?.id, saved.id)
    }

    func testFirstSyncUnionMergesLocalAndCloudMemosByUUID() async throws {
        let localOnlyID = UUID()
        let cloudOnlyID = UUID()
        let sharedID = UUID()

        let localOnly = SyncedMemoPayload(
            id: localOnlyID,
            characterName: "Jin",
            title: "Local Only",
            body: "Local Only\nFrom this device",
            isPinned: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            pinUpdatedAt: nil,
            cloudSystemFields: nil
        )
        let localOlderShared = SyncedMemoPayload(
            id: sharedID,
            characterName: "Kazuya",
            title: "Older Shared",
            body: "Older Shared\nStale body",
            isPinned: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            pinUpdatedAt: nil,
            cloudSystemFields: nil
        )
        try storage.upsertRemotePayload(localOnly)
        try storage.upsertRemotePayload(localOlderShared)

        let cloudOnly = SyncedMemoPayload(
            id: cloudOnlyID,
            characterName: "Nina",
            title: "Cloud Only",
            body: "Cloud Only\nFrom iPad",
            isPinned: true,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
            pinUpdatedAt: nil,
            cloudSystemFields: Data("tag-cloud-only".utf8)
        )
        let cloudNewerShared = SyncedMemoPayload(
            id: sharedID,
            characterName: "Kazuya",
            title: "Newer Shared",
            body: "Newer Shared\nUpdated on iPad",
            isPinned: true,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_400),
            pinUpdatedAt: nil,
            cloudSystemFields: Data("tag-shared-v2".utf8)
        )
        transport.cloudRecords[cloudOnlyID] = cloudOnly
        transport.cloudRecords[sharedID] = cloudNewerShared

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        let mergedLocal = Dictionary(uniqueKeysWithValues: try storage.fetchAllPayloads().map { ($0.id, $0) })
        XCTAssertEqual(Set(mergedLocal.keys), Set([localOnlyID, cloudOnlyID, sharedID]))
        XCTAssertEqual(mergedLocal[localOnlyID]?.title, "Local Only")
        XCTAssertEqual(mergedLocal[cloudOnlyID]?.title, "Cloud Only")
        XCTAssertEqual(mergedLocal[sharedID]?.title, "Newer Shared")
        XCTAssertEqual(mergedLocal[sharedID]?.cloudSystemFields, Data("tag-shared-v2".utf8))

        // Local-only memo was uploaded to CloudKit.
        XCTAssertEqual(transport.cloudRecords[localOnlyID]?.title, "Local Only")
        XCTAssertNotNil(mergedLocal[localOnlyID]?.cloudSystemFields)
        XCTAssertTrue(preferences.hasCompletedInitialSync)
    }

    func testBidirectionalCRUDAndLiveMemoListRefresh() async throws {
        let repository = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let viewModel = MemoViewModel(
            memoRepository: repository,
            remoteChangesPublisher: service.remoteChangesPublisher
        )
        try viewModel.fetch()

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        // Local create -> uploaded to cloud.
        try viewModel.create(character: "Steve", title: "Combo", body: "Combo\nb+1 counter", isPinned: false)
        await service.syncNow()
        let created = try XCTUnwrap(viewModel.memos.first)
        XCTAssertEqual(transport.cloudRecords[created.id]?.title, "Combo")
        XCTAssertNotNil(try storage.fetchPayload(id: created.id)?.cloudSystemFields)

        // Local update -> uploaded to cloud.
        var edited = created
        edited.title = "Combo Updated"
        edited.body = "Combo Updated\nb+1 into flicker"
        _ = try viewModel.update(memo: edited)
        await service.syncNow()
        XCTAssertEqual(transport.cloudRecords[created.id]?.title, "Combo Updated")

        // Remote create while search filter is active -> MemoViewModel reloads and respects filter.
        viewModel.filter(by: "Matchup")
        let remoteID = UUID()
        let remoteMemo = SyncedMemoPayload(
            id: remoteID,
            characterName: "Bryan",
            title: "Bryan Matchup",
            body: "Bryan Matchup\nSidestep right",
            isPinned: false,
            updatedAt: Date().addingTimeInterval(10),
            pinUpdatedAt: nil,
            cloudSystemFields: Data("tag-remote-1".utf8)
        )
        await transport.deliverRemoteChanges(records: [remoteMemo], deletions: [])
        XCTAssertEqual(viewModel.memos.count, 2)
        XCTAssertEqual(viewModel.filteredMemos.map(\.id), [remoteID])

        // Remote delete -> removes locally and refreshes MemoViewModel.
        await transport.deliverRemoteChanges(records: [], deletions: [remoteID])
        XCTAssertEqual(viewModel.memos.map(\.id), [created.id])
        XCTAssertTrue(viewModel.filteredMemos.isEmpty)

        // Local delete -> propagates deletion to cloud.
        try viewModel.delete(memos: [edited])
        await service.syncNow()
        XCTAssertNil(transport.cloudRecords[created.id])
        XCTAssertTrue(transport.deletedRecordIDs.contains(created.id))
    }

    func testFrameDataReplacementPreservesMemosAndSyncMetadata() async throws {
        let memoID = UUID()
        let pinDate = Date(timeIntervalSince1970: 1_700_123_456)
        let systemFields = Data("ck-system-fields-v1".utf8)
        let memo = SyncedMemoPayload(
            id: memoID,
            characterName: "Jin",
            title: "Keep Across Frame Update",
            body: "Keep Across Frame Update\nImportant notes",
            isPinned: true,
            updatedAt: Date(timeIntervalSince1970: 1_700_100_000),
            pinUpdatedAt: pinDate,
            cloudSystemFields: systemFields
        )
        try storage.upsertRemotePayload(memo)

        let character = Character(id: 1, nameEN: "Jin", nameKR: "진", imageURL: "https://example.com/jin.png")
        let move = Move(
            id: 10,
            sortOrder: 1,
            characterName: "Jin",
            section: "일반",
            skillNameEN: "1,2",
            skillNameKR: "원투",
            skillNickname: nil,
            command: "LP,RP",
            judgment: "상,상",
            damage: "15",
            startupFrame: "10",
            guardFrame: "-1",
            hitFrame: "+8",
            counterFrame: "+8",
            attribute: nil,
            description: nil,
            commandEnglish: "1,2",
            descriptionEnglish: nil
        )
        try await coreData.replaceFrameData(characters: [character], moves: [move])

        let preserved = try XCTUnwrap(try storage.fetchPayload(id: memoID))
        XCTAssertEqual(preserved.title, "Keep Across Frame Update")
        XCTAssertEqual(preserved.pinUpdatedAt, pinDate)
        XCTAssertEqual(preserved.cloudSystemFields, systemFields)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        XCTAssertEqual(Set(transport.cloudRecords.keys), [memoID])
    }

    func testManualDisableAndReenablePreservesLocalAndCloudData() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memo = try repo.save(character: "Paul", title: "Deathfist", body: "Deathfist\nPunish -17", isPinned: false)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        XCTAssertEqual(transport.cloudRecords[memo.id]?.title, "Deathfist")

        await service.setUserSyncEnabledAndWait(false)
        XCTAssertEqual(service.syncState, .disabled)
        XCTAssertEqual(transport.stopCount, 1)
        XCTAssertEqual(try repo.fetchMemos().map(\.id), [memo.id])
        XCTAssertEqual(transport.cloudRecords[memo.id]?.id, memo.id)

        await service.setUserSyncEnabledAndWait(true)
        XCTAssertEqual(transport.startCount, 2)
        if case .idle = service.syncState {
            // Expected
        } else {
            XCTFail("Expected idle after re-enabling sync, got \(service.syncState)")
        }
    }

    func testOfflineConcurrentContentConflictResolvesWithLastWriteWinsAndServerRecordChanged() async throws {
        let memoID = UUID()
        let baseDate = Date(timeIntervalSince1970: 1_700_200_000)
        let localOlder = SyncedMemoPayload(
            id: memoID,
            characterName: "Jin",
            title: "Offline A",
            body: "Offline A\nOlder edit",
            isPinned: false,
            updatedAt: baseDate.addingTimeInterval(10),
            pinUpdatedAt: baseDate,
            cloudSystemFields: Data("tag-v1".utf8)
        )
        try storage.upsertRemotePayload(localOlder)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        // Server has a newer body (remote wins via serverRecordChanged failure).
        let serverNewer = SyncedMemoPayload(
            id: memoID,
            characterName: "Jin",
            title: "Offline B",
            body: "Offline B\nNewer server edit",
            isPinned: false,
            updatedAt: baseDate.addingTimeInterval(30),
            pinUpdatedAt: baseDate,
            cloudSystemFields: Data("tag-v2".utf8)
        )
        await transport.deliverEvent(.failedRecordSaves([
            MemoCloudRecordSaveFailure(id: memoID, serverRecord: serverNewer, failureCode: .syncError)
        ]))
        let afterRemoteWin = try XCTUnwrap(try storage.fetchPayload(id: memoID))
        XCTAssertEqual(afterRemoteWin.title, "Offline B")
        XCTAssertEqual(afterRemoteWin.cloudSystemFields, Data("tag-v2".utf8))

        // Local becomes newer than server -> local wins and re-schedules upload with latest server tag.
        let localNewest = SyncedMemoPayload(
            id: memoID,
            characterName: "Jin",
            title: "Offline A2",
            body: "Offline A2\nNewest local edit",
            isPinned: false,
            updatedAt: baseDate.addingTimeInterval(60),
            pinUpdatedAt: baseDate,
            cloudSystemFields: Data("tag-v2".utf8)
        )
        try storage.upsertRemotePayload(localNewest)
        let staleServer = SyncedMemoPayload(
            id: memoID,
            characterName: "Jin",
            title: "Stale Server",
            body: "Stale Server\nOlder",
            isPinned: false,
            updatedAt: baseDate.addingTimeInterval(40),
            pinUpdatedAt: baseDate,
            cloudSystemFields: Data("tag-v3".utf8)
        )
        await transport.deliverEvent(.failedRecordSaves([
            MemoCloudRecordSaveFailure(id: memoID, serverRecord: staleServer, failureCode: .syncError)
        ]))
        let afterLocalWin = try XCTUnwrap(try storage.fetchPayload(id: memoID))
        XCTAssertEqual(afterLocalWin.title, "Offline A2")
        XCTAssertEqual(afterLocalWin.cloudSystemFields, Data("tag-v3".utf8))
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.save(memoID)))
    }

    func testPinOnlyTogglePreservesUpdatedAtAndSyncsAcrossDevicesViaPinUpdatedAt() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let saved = try repo.save(character: "Kazuya", title: "EWGF", body: "EWGF\n13f punish", isPinned: false)
        let originalUpdatedAt = saved.updatedAt
        let originalPinUpdatedAt = try XCTUnwrap(try storage.fetchPayload(id: saved.id)?.pinUpdatedAt)

        try await Task.sleep(for: .milliseconds(20))
        var pinned = saved
        pinned.isPinned = true
        let updated = try XCTUnwrap(try repo.update(memo: pinned))
        XCTAssertEqual(updated.updatedAt, originalUpdatedAt, "Pin-only toggle must keep updatedAt unchanged")

        let payloadAfterPin = try XCTUnwrap(try storage.fetchPayload(id: saved.id))
        let newPinUpdatedAt = try XCTUnwrap(payloadAfterPin.pinUpdatedAt)
        XCTAssertGreaterThan(newPinUpdatedAt, originalPinUpdatedAt)

        // Concurrent merge: Device A edited body (newer updatedAt, older pinUpdatedAt) while Device B toggled pin (older updatedAt, newer pinUpdatedAt).
        let deviceALocal = SyncedMemoPayload(
            id: saved.id,
            characterName: "Kazuya",
            title: "EWGF v2",
            body: "EWGF v2\nUpdated body",
            isPinned: false,
            updatedAt: originalUpdatedAt.addingTimeInterval(120),
            pinUpdatedAt: originalUpdatedAt,
            cloudSystemFields: Data("tag-1".utf8)
        )
        try storage.upsertRemotePayload(deviceALocal)

        let deviceBRemote = SyncedMemoPayload(
            id: saved.id,
            characterName: "Kazuya",
            title: "EWGF",
            body: "EWGF\n13f punish",
            isPinned: true,
            updatedAt: originalUpdatedAt,
            pinUpdatedAt: originalUpdatedAt.addingTimeInterval(60),
            cloudSystemFields: Data("tag-2".utf8)
        )
        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        await transport.deliverRemoteChanges(records: [deviceBRemote], deletions: [])

        let merged = try XCTUnwrap(try storage.fetchPayload(id: saved.id))
        XCTAssertEqual(merged.title, "EWGF v2", "Newer local body must win")
        XCTAssertTrue(merged.isPinned, "Newer remote pin toggle must win independently of updatedAt")
        XCTAssertEqual(merged.pinUpdatedAt, originalUpdatedAt.addingTimeInterval(60))
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.save(saved.id)), "Merged winner must push back to cloud")
    }

    func testOfflineDeletionPersistsInPendingQueueAndPropagatesOnReconnect() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memo = try repo.save(character: "Bryan", title: "Taunt Jet Upper", body: "Taunt Jet Upper\nPractice", isPinned: false)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        XCTAssertNotNil(transport.cloudRecords[memo.id])

        // Go offline and delete locally.
        transport.sendError = MemoCloudSyncError.failure(.network)
        try repo.delete(memo: memo)
        await service.syncNow()
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.delete(memo.id)))
        XCTAssertEqual(service.syncState, .error(.network))
        XCTAssertTrue(try repo.fetchMemos().isEmpty, "Stale server record must not resurrect offline deletion")

        // Simulate app relaunch with network restored.
        let relaunchedTransport = FakeMemoCloudSyncTransport()
        relaunchedTransport.cloudRecords = transport.cloudRecords
        let relaunchedService = MemoCloudSyncService(
            purchases: purchases,
            storage: storage,
            transport: relaunchedTransport,
            preferences: preferences,
            startsAutomatically: false
        )
        await relaunchedService.reconcileNow()
        XCTAssertTrue(relaunchedTransport.deletedRecordIDs.contains(memo.id))
        XCTAssertNil(relaunchedTransport.cloudRecords[memo.id])
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
    }

    func testAccountSignOutAndAccountSwitchPreserveLocalMemosAndResetMetadata() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memo = try repo.save(character: "Nina", title: "Hayashida", body: "Hayashida\nStep", isPinned: false)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        await transport.deliverEvent(.stateUpdated(Data("token-account-A".utf8)))
        XCTAssertNotNil(preferences.stateSerialization)
        XCTAssertNotNil(try storage.fetchPayload(id: memo.id)?.cloudSystemFields)

        // Sign out preserves local memos and pauses sync.
        await transport.deliverEvent(.accountChanged(.signOut))
        XCTAssertEqual(service.syncState, .accountUnavailable(.noAccount))
        XCTAssertEqual(try repo.fetchMemos().map(\.id), [memo.id])

        // A new engine checks account status after sign-out. A switch from
        // that engine clears the old account’s metadata and pending deletes.
        await service.reconcileNow()
        preferences.pendingDeleteIDs = [UUID()]
        let oldAccountID = UUID()
        try storage.upsertPendingChanges([.delete(oldAccountID)])
        transport.cloudRecords.removeAll()
        await transport.deliverEvent(.accountChanged(.switchAccounts))
        XCTAssertNil(preferences.stateSerialization)
        XCTAssertTrue(preferences.pendingDeleteIDs.isEmpty)
        XCTAssertFalse(try storage.fetchPendingChanges().contains(.delete(oldAccountID)))
        XCTAssertFalse(transport.deletedRecordIDs.contains(oldAccountID))
        XCTAssertEqual(try repo.fetchMemos().map(\.id), [memo.id])
        XCTAssertEqual(transport.cloudRecords[memo.id]?.title, "Hayashida")
    }

    func testActiveEditorProtectsInputWhileReadingModeRefreshesOnRemoteChanges() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memoViewModel = MemoViewModel(
            memoRepository: repo,
            remoteChangesPublisher: service.remoteChangesPublisher
        )
        try memoViewModel.create(character: "Jin", title: "Original", body: "Original\nLine 1", isPinned: false)
        let original = try XCTUnwrap(memoViewModel.memos.first)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        let composeVM = MemoComposeViewModel(
            memoViewModel: memoViewModel,
            memo: original,
            analytics: NoOpAnalyticsClient()
        )
        let composeVC = MemoComposeViewController(
            composeViewModel: composeVM,
            characterListViewModel: SyncTestCharacters(),
            analytics: NoOpAnalyticsClient(),
            makeCharacterSelectViewController: { fatalError("Unused in test") }
        )
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        navigation.pushViewController(composeVC, animated: false)
        composeVC.loadViewIfNeeded()

        // 1. Reading mode refreshes cleanly on remote update.
        let remoteV2 = SyncedMemoPayload(
            id: original.id,
            characterName: "Kazuya",
            title: "Remote V2",
            body: "Remote V2\nUpdated from iPad",
            isPinned: true,
            updatedAt: original.updatedAt.addingTimeInterval(30),
            pinUpdatedAt: original.updatedAt.addingTimeInterval(30),
            cloudSystemFields: Data("tag-v2".utf8)
        )
        await transport.deliverRemoteChanges(records: [remoteV2], deletions: [])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(composeVM.memo?.title, "Remote V2")
        XCTAssertEqual(composeVM.characterName, "Kazuya")
        XCTAssertTrue(composeVM.isPinned)
        let readingViews = descendants(of: composeVC.view).filter { !$0.isHidden }
        XCTAssertTrue(readingViews.compactMap { ($0 as? UILabel)?.text }.contains("Remote V2"))
        XCTAssertTrue(readingViews.compactMap { ($0 as? UITextView)?.attributedText?.string }
            .contains("Updated from iPad"))

        // 2. Editing mode protects active input from remote update AND remote deletion.
        composeVM.beginEditing()
        let composeView = try XCTUnwrap(composeVC.view as? MemoComposeView)
        composeView.titleField.text = "My Local Typing"
        composeView.bodyField.text = "Unsaved combo notes"

        let remoteV3 = SyncedMemoPayload(
            id: original.id,
            characterName: "Paul",
            title: "Remote V3",
            body: "Remote V3\nShould not overwrite",
            isPinned: false,
            updatedAt: original.updatedAt.addingTimeInterval(60),
            pinUpdatedAt: original.updatedAt.addingTimeInterval(60),
            cloudSystemFields: Data("tag-v3".utf8)
        )
        await transport.deliverRemoteChanges(records: [remoteV3], deletions: [])
        await transport.deliverRemoteChanges(records: [], deletions: [original.id])
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(composeView.titleField.text, "My Local Typing")
        XCTAssertEqual(composeView.bodyField.text, "Unsaved combo notes")
        XCTAssertTrue(navigation.topViewController === composeVC, "Must not pop while user is actively editing")

        // Finishing edit after remote deletion re-creates the memo cleanly instead of failing.
        let saveResult = composeVM.finishEditing(title: composeView.titleContent, body: composeView.bodyContent)
        XCTAssertEqual(saveResult, .persisted)
        let recreated = try XCTUnwrap(composeVM.memo)
        XCTAssertEqual(recreated.title, "My Local Typing")

        // 3. Reading mode pops cleanly when the memo is deleted remotely.
        await transport.deliverRemoteChanges(records: [], deletions: [recreated.id])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(navigation.topViewController === root)
    }

    func testManualBackupImportRemainsFreeAndAutoSyncsForSyncedTK8ProUsers() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memoViewModel = MemoViewModel(memoRepository: repo)
        let codec = MemoBackupCodec()

        // 1. Free user (.notPurchased) can import .tk8memos locally without CloudKit starting.
        purchases.setEntitlement(.notPurchased)
        await service.reconcileNow()

        let freeMemo = Memo(
            id: UUID(),
            characterName: "Jin",
            title: "Free Backup",
            body: "Free Backup\nWorks offline & free",
            isPinned: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_300_000)
        )
        let freeBackupData = try codec.encode(memos: [freeMemo])
        let freeResult = try memoViewModel.importMemos(from: freeBackupData)
        XCTAssertEqual(freeResult, MemoImportResult(insertedCount: 1, updatedCount: 0, skippedCount: 0))
        XCTAssertEqual(transport.startCount, 0)
        XCTAssertTrue(transport.cloudRecords.isEmpty)

        // 2. Synced TK8 Pro user imports 1 new, 1 newer update, and 1 older skipped memo.
        let keepNewerLocal = Memo(
            id: UUID(),
            characterName: "Paul",
            title: "Local Newer",
            body: "Local Newer\nStay untouched",
            isPinned: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_400_500)
        )
        _ = try repo.upsert(memos: [keepNewerLocal])

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        transport.scheduledHistory.removeAll()

        let importedNew = Memo(
            id: UUID(),
            characterName: "Steve",
            title: "Imported New",
            body: "Imported New\nUpload me",
            isPinned: true,
            updatedAt: Date(timeIntervalSince1970: 1_700_400_600)
        )
        let importedUpdate = Memo(
            id: freeMemo.id,
            characterName: "Jin",
            title: "Free Backup Updated",
            body: "Free Backup Updated\nUpload update",
            isPinned: true,
            updatedAt: Date(timeIntervalSince1970: 1_700_400_700)
        )
        let importedOlderSkip = Memo(
            id: keepNewerLocal.id,
            characterName: "Paul",
            title: "Older Backup",
            body: "Older Backup\nShould skip",
            isPinned: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_400_100)
        )
        let proBackupData = try codec.encode(memos: [importedNew, importedUpdate, importedOlderSkip])
        let proResult = try memoViewModel.importMemos(from: proBackupData)
        XCTAssertEqual(proResult, MemoImportResult(insertedCount: 1, updatedCount: 1, skippedCount: 1))

        await service.syncNow()
        XCTAssertEqual(transport.cloudRecords[importedNew.id]?.title, "Imported New")
        XCTAssertEqual(transport.cloudRecords[importedUpdate.id]?.title, "Free Backup Updated")
        XCTAssertFalse(transport.scheduledHistory.contains(.save(keepNewerLocal.id)), "Skipped older backup memo must not re-upload")
    }
    func testOutboxCommitsAndRollsBackWithAllRepositoryWrites() throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData)
        let failure = CocoaError(.fileWriteOutOfSpace)
        coreData.saveError = failure
        XCTAssertThrowsError(try repo.save(character: "Jin", title: "Fail", body: "Fail", isPinned: false))
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
        XCTAssertTrue(try repo.fetchMemos().isEmpty)

        coreData.saveError = nil
        let original = try repo.save(character: "Jin", title: "Original", body: "Original", isPinned: false)
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(original.id)])
        var edited = original
        edited.isPinned = true
        var imported = testPayload(title: "Imported").memo
        imported.updatedAt = Date()

        coreData.saveError = failure
        XCTAssertThrowsError(try repo.update(memo: edited))
        XCTAssertThrowsError(try repo.delete(memo: original))
        XCTAssertThrowsError(try repo.upsert(memos: [imported]))
        XCTAssertThrowsError(try repo.restore(memos: [edited, imported]))
        XCTAssertEqual(try repo.fetchMemos(), [original])
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(original.id)])
        coreData.saveError = nil

        _ = try repo.upsert(memos: [imported])
        try repo.delete(memo: original)
        XCTAssertEqual(Set(try storage.fetchPendingChanges().map(\.id)), [original.id, imported.id])
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.delete(original.id)))
        _ = try repo.restore(memos: [edited])
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.save(original.id)))
        XCTAssertFalse(try storage.fetchPendingChanges().contains(.delete(original.id)))
    }

    func testSyncOffAndLockedQueueEditsAndDeletesUntilReenabled() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] in service?.handleLocalChange($0) }
        let deletedOff = try repo.save(character: "Jin", title: "Delete off", body: "", isPinned: false)
        let deletedLocked = try repo.save(character: "Jin", title: "Delete locked", body: "", isPinned: false)
        var edited = try repo.save(character: "Jin", title: "Edit", body: "Edit", isPinned: false)
        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        await service.setUserSyncEnabledAndWait(false)
        edited.body = "Edited offline"
        _ = try repo.update(memo: edited)
        try repo.delete(memo: deletedOff)
        purchases.setEntitlement(.notPurchased)
        await service.setUserSyncEnabledAndWait(true)
        try repo.delete(memo: deletedLocked)
        await service.syncNow()

        XCTAssertEqual(service.syncState, .locked)
        XCTAssertEqual(transport.cloudRecords[edited.id]?.body, "Edit")
        XCTAssertNotNil(transport.cloudRecords[deletedOff.id])
        XCTAssertNotNil(transport.cloudRecords[deletedLocked.id])
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.delete(deletedOff.id)))
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.delete(deletedLocked.id)))

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        XCTAssertEqual(transport.cloudRecords[edited.id]?.body, "Edited offline")
        XCTAssertNil(transport.cloudRecords[deletedOff.id])
        XCTAssertNil(transport.cloudRecords[deletedLocked.id])
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
    }

    func testMigratesLegacyQueueWithoutOverwritingNewerTransactionalIntent() async throws {
        preferences.hasCompletedInitialSync = true
        let memo = testPayload(title: "Legacy save")
        let oldDelete = UUID()
        let newerDelete = UUID()
        try storage.upsertRemotePayload(memo)
        try storage.upsertPendingChanges([.delete(newerDelete)])
        preferences.pendingSaveIDs = [memo.id, newerDelete]
        preferences.pendingDeleteIDs = [oldDelete]
        purchases.setEntitlement(.adFree)
        await service.reconcileNow()

        XCTAssertEqual(transport.cloudRecords[memo.id]?.title, memo.title)
        XCTAssertEqual(transport.deletedRecordIDs, [oldDelete, newerDelete])
        XCTAssertTrue(preferences.pendingSaveIDs.isEmpty)
        XCTAssertTrue(preferences.pendingDeleteIDs.isEmpty)
    }

    func testOldAcknowledgementsKeepNewerSaveAndOppositeOperations() async throws {
        preferences.hasCompletedInitialSync = true
        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        let repo = DefaultMemoRepository(coreDataManager: coreData)
        let original = try repo.save(character: "Jin", title: "Note", body: "v1", isPinned: false)
        let sentV1 = try XCTUnwrap(storage.fetchPayload(id: original.id))
        var newer = original
        newer.body = "v2"
        _ = try repo.update(memo: newer)
        await transport.deliverEvent(.savedRecords([sentV1]))
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(original.id)])
        try repo.delete(memo: newer)
        await transport.deliverEvent(.savedRecords([sentV1]))
        XCTAssertEqual(try storage.fetchPendingChanges(), [.delete(original.id)])
        try repo.restore(memos: [newer])
        await transport.deliverEvent(.deletedRecords([original.id]))
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(original.id)])
    }

    func testCloudKitDeleteAndSaveFailureClassification() {
        let id = UUID()
        XCTAssertEqual(CloudKitMemoSyncTransport.mapDeleteResult(id: id, error: CKError(.unknownItem)),
                       .deletedRecords([id]))
        XCTAssertEqual(CloudKitMemoSyncTransport.mapDeleteResult(id: id, error: CKError(.zoneNotFound)),
                       .deletedRecords([id]))
        XCTAssertEqual(CloudKitMemoSyncTransport.mapDeleteResult(id: id, error: CKError(.networkFailure)),
                       .failedRecordDeletes([.init(id: id, failureCode: .network)]))
        XCTAssertEqual(CloudKitMemoSyncTransport.mapSaveFailure(id: id, error: CKError(.zoneNotFound)).kind, .zoneNotFound)
        XCTAssertEqual(CloudKitMemoSyncTransport.mapSaveFailure(id: id, error: CKError(.userDeletedZone)).kind, .userDeletedZone)
        XCTAssertEqual(CloudKitMemoSyncTransport.mapSaveFailure(id: id, error: CKError(.serverRecordChanged)).kind, .serverRecordChanged)
    }

    func testCloudKitFetchZoneErrorClassification() {
        XCTAssertEqual(CloudKitMemoSyncTransport.mapFetchZoneError(CKError(.zoneNotFound)), .zoneDeleted(.deleted))
        XCTAssertEqual(CloudKitMemoSyncTransport.mapFetchZoneError(CKError(.userDeletedZone)), .zoneDeleted(.purged))
        XCTAssertEqual(CloudKitMemoSyncTransport.mapFetchZoneError(CKError(.networkFailure)), .syncFailed(.network))
    }

    func testAutomaticFetchRetryAfterNetworkFailureCommitsOnlySuccessfulCursor() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        preferences.hasCompletedInitialSync = true
        gated.fetchEvents = [.stateUpdated(Data([1])), .syncFailed(.network)]
        await sync.reconcileNow()
        XCTAssertEqual(sync.syncState, .error(.network))
        XCTAssertNotEqual(preferences.stateSerialization, Data([1]))

        let id = UUID()
        try storage.upsertPendingChanges([.delete(id)])
        await gated.deliver(.fetchStarted)
        await gated.deliver(.stateUpdated(Data([2])))
        await gated.deliver(.fetchFinished)
        XCTAssertEqual(preferences.stateSerialization, Data([2]))
        XCTAssertTrue(gated.scheduled.contains(.delete(id)))
    }

    func testDeleteFailureKeepsOutboxAndCannotBecomeIdleOnSendCompletion() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        preferences.hasCompletedInitialSync = true
        let oldSyncDate = Date(timeIntervalSince1970: 100)
        preferences.lastSyncedAt = oldSyncDate
        let id = UUID()
        try storage.upsertPendingChanges([.delete(id)])
        gated.sendEvents = [
            .failedRecordDeletes([.init(id: id, failureCode: .network)]),
            .syncCompleted(Date())
        ]
        await sync.reconcileNow()
        XCTAssertEqual(sync.syncState, .error(.network))
        XCTAssertEqual(preferences.lastSyncedAt, oldSyncDate)
        XCTAssertEqual(try storage.fetchPendingChanges(), [.delete(id)])

        gated.sendEvents = [.deletedRecords([id]), .syncCompleted(Date())]
        await sync.syncNow()
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
        XCTAssertGreaterThan(try XCTUnwrap(preferences.lastSyncedAt), oldSyncDate)
    }

    func testMissingZoneClearsTagsRecreatesZoneAndRequeuesLocalMemos() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        preferences.hasCompletedInitialSync = true
        let one = testPayload(title: "One")
        let two = testPayload(title: "Two")
        try storage.upsertRemotePayload(one)
        try storage.upsertRemotePayload(two)
        try storage.upsertPendingChanges([.save(one.id)])
        gated.sendEvents = [.failedRecordSaves([
            CloudKitMemoSyncTransport.mapSaveFailure(id: one.id, error: CKError(.zoneNotFound))
        ])]
        await sync.reconcileNow()

        XCTAssertEqual(gated.zoneRecreates, 1)
        XCTAssertNil(try storage.fetchPayload(id: one.id)?.cloudSystemFields)
        XCTAssertNil(try storage.fetchPayload(id: two.id)?.cloudSystemFields)
        XCTAssertTrue(try storage.fetchPendingChanges().contains(.save(two.id)))
        XCTAssertTrue(gated.scheduled.contains(.save(two.id)))
    }

    func testMissingZoneDuringFetchRecreatesZoneAndUploadsLocalMemosInSameCycle() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        let savedCursor = Data([1])
        preferences.stateSerialization = savedCursor
        preferences.hasCompletedInitialSync = true
        let local = testPayload(title: "Recover from missing zone")
        try storage.upsertRemotePayload(local)
        gated.fetchEvents = [CloudKitMemoSyncTransport.mapFetchZoneError(CKError(.zoneNotFound))]
        let newSystemFields = Data([2])
        gated.acknowledgedSaveID = local.id
        gated.acknowledgedSystemFields = newSystemFields

        await sync.reconcileNow()

        XCTAssertEqual(gated.startCursors, [savedCursor])
        XCTAssertEqual(gated.fetchCount, 1)
        XCTAssertEqual(gated.zoneRecreates, 1)
        XCTAssertEqual(gated.sendCount, 1)
        let uploaded = try XCTUnwrap(gated.uploadedPayload)
        XCTAssertEqual(uploaded.memo, local.memo)
        XCTAssertNil(uploaded.cloudSystemFields)
        XCTAssertEqual(try storage.fetchPayload(id: local.id)?.cloudSystemFields, newSystemFields)
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
        XCTAssertEqual(sync.syncState, .idle(lastSyncedAt: try XCTUnwrap(preferences.lastSyncedAt)))
    }

    func testZoneDeletionAndEncryptionResetRebuildButPurgeDisablesAndPreservesMemos() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        preferences.hasCompletedInitialSync = true
        let local = testPayload(title: "Preserve")
        try storage.upsertRemotePayload(local)
        await sync.reconcileNow()

        for reason: MemoCloudZoneDeletion in [.deleted, .encryptedDataReset] {
            try storage.updateCloudSystemFields(local.cloudSystemFields, for: local.id)
            await gated.deliver(.zoneDeleted(reason))
            XCTAssertTrue(sync.isUserSyncEnabled)
            XCTAssertNil(try storage.fetchPayload(id: local.id)?.cloudSystemFields)
            XCTAssertTrue(try storage.fetchPendingChanges().contains(.save(local.id)))
        }
        XCTAssertEqual(gated.zoneRecreates, 2)

        await gated.deliver(.stateUpdated(Data([1])))
        try storage.updateCloudSystemFields(local.cloudSystemFields, for: local.id)
        let sendsBeforePurge = gated.sendCount
        await gated.deliver(.zoneDeleted(.purged))
        await gated.deliver(.stateUpdated(Data([2])))
        await sync.syncNow()
        XCTAssertEqual(sync.syncState, .disabled)
        XCTAssertFalse(sync.isUserSyncEnabled)
        XCTAssertEqual(gated.sendCount, sendsBeforePurge)
        XCTAssertNil(preferences.stateSerialization)
        XCTAssertNil(try storage.fetchPayload(id: local.id)?.cloudSystemFields)
        XCTAssertEqual(try storage.fetchPayload(id: local.id)?.memo, local.memo)
    }

    func testAccountAndStartSuspensionsCannotReactivateAfterDisableOrRevocation() async {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        let accountGate = SyncTestGate()
        gated.accountGate = accountGate
        let first = Task { await sync.reconcileNow() }
        await accountGate.waitForEntry()
        sync.setUserSyncEnabled(false)
        accountGate.release()
        await first.value
        XCTAssertEqual(sync.syncState, .disabled)
        XCTAssertTrue(gated.startCursors.isEmpty)

        gated.accountGate = nil
        let startGate = SyncTestGate()
        gated.startGate = startGate
        let second = Task { await sync.setUserSyncEnabledAndWait(true) }
        await startGate.waitForEntry()
        purchases.setEntitlement(.notPurchased)
        await sync.reconcileNow()
        startGate.release()
        await second.value
        XCTAssertEqual(sync.syncState, .locked)
        XCTAssertEqual(gated.stopCount, 1)
        XCTAssertEqual(gated.fetchCount, 0)
        XCTAssertFalse(preferences.hasCompletedInitialSync)
    }

    func testReconcileDuringHealthyFetchKeepsTransportAndCompletesCycle() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        let gate = SyncTestGate()
        gated.fetchGate = gate
        let remote = testPayload(title: "Fetched by the active cycle")
        gated.fetchEvents = [.fetchedRecords([remote])]
        let cycle = Task { await sync.reconcileNow() }
        await gate.waitForEntry()
        gated.fetchGate = nil

        let reconciled = expectation(description: "Second reconcile returns during the active fetch")
        let secondReconcile = Task {
            await sync.reconcileNow()
            reconciled.fulfill()
        }
        guard await XCTWaiter.fulfillment(of: [reconciled], timeout: 2) == .completed else {
            gate.release()
            await cycle.value
            await secondReconcile.value
            XCTFail("Second reconcile waited for the active fetch")
            return
        }
        await secondReconcile.value

        XCTAssertEqual(gated.stopCount, 0)
        XCTAssertEqual(gated.startCursors.count, 1)
        XCTAssertEqual(gated.fetchCount, 1)
        XCTAssertEqual(gated.sendCount, 0)
        XCTAssertEqual(sync.syncState, .syncing)

        gate.release()
        await cycle.value

        XCTAssertEqual(gated.sendCount, 1)
        XCTAssertEqual(try storage.fetchPayload(id: remote.id), remote)
        XCTAssertEqual(sync.syncState, .idle(lastSyncedAt: try XCTUnwrap(preferences.lastSyncedAt)))
    }

    func testFetchApplyPrecedesSendAndDisablingDuringSendInvalidatesCompletion() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        let fetchGate = SyncTestGate()
        let sendGate = SyncTestGate()
        gated.fetchGate = fetchGate
        gated.sendGate = sendGate
        let received = testPayload(title: "Remote before send")
        gated.fetchEvents = [.fetchedRecords([received]), .stateUpdated(Data([3]))]
        gated.sendEvents = [.stateUpdated(Data([4])), .syncCompleted(Date())]
        let cycle = Task { await sync.reconcileNow() }
        await fetchGate.waitForEntry()
        XCTAssertNil(try storage.fetchPayload(id: received.id))
        XCTAssertEqual(gated.sendCount, 0)
        fetchGate.release()
        await sendGate.waitForEntry()
        XCTAssertEqual(try storage.fetchPayload(id: received.id), received)
        XCTAssertEqual(preferences.stateSerialization, Data([3]))

        sync.setUserSyncEnabled(false)
        sendGate.release()
        await cycle.value
        XCTAssertEqual(sync.syncState, .disabled)
        XCTAssertFalse(preferences.hasCompletedInitialSync)
        XCTAssertNil(preferences.lastSyncedAt)
        XCTAssertEqual(preferences.stateSerialization, Data([3]))
    }

    func testDisablingDuringFetchDropsLateRemoteEventsAndSkipsSend() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        let gate = SyncTestGate()
        gated.fetchGate = gate
        let late = testPayload(title: "Late record")
        gated.fetchEvents = [.fetchedRecords([late]), .stateUpdated(Data([8])), .syncCompleted(Date())]
        let cycle = Task { await sync.reconcileNow() }
        await gate.waitForEntry()
        await sync.setUserSyncEnabledAndWait(false)
        gate.release()
        await cycle.value

        XCTAssertEqual(sync.syncState, .disabled)
        XCTAssertNil(try storage.fetchPayload(id: late.id))
        XCTAssertNil(preferences.stateSerialization)
        XCTAssertFalse(preferences.hasCompletedInitialSync)
        XCTAssertEqual(gated.sendCount, 0)
    }

    func testForegroundFetchCannotPublishSuccessAfterEntitlementRevocation() async {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        await sync.reconcileNow()
        let previousSync = preferences.lastSyncedAt
        let gate = SyncTestGate()
        gated.fetchGate = gate
        gated.fetchEvents = [.stateUpdated(Data([9])), .syncCompleted(Date())]

        let foreground = Task { await sync.handleDidBecomeActive() }
        await gate.waitForEntry()
        purchases.setEntitlement(.notPurchased)
        await sync.reconcileNow()
        gate.release()
        await foreground.value

        XCTAssertEqual(sync.syncState, .locked)
        XCTAssertEqual(preferences.lastSyncedAt, previousSync)
        XCTAssertNil(preferences.stateSerialization)
        XCTAssertEqual(gated.sendCount, 1)
    }

    func testStoppedCloudKitTransportDropsStaleForwardsAndRecordRequests() async {
        let cloudKit = CloudKitMemoSyncTransport()
        let delegate = RecordingCloudKitDelegate()
        cloudKit.delegate = delegate
        let token = cloudKit.activateTokenForTesting()
        let payload = testPayload(title: "Active record request")
        delegate.payload = payload
        let zoneID = CKRecordZone.ID(zoneName: MemoCloudSyncContainerConfig.zoneName)
        let recordID = CKRecord.ID(recordName: payload.id.uuidString, zoneID: zoneID)

        await cloudKit.forward(.stateUpdated(Data([1])), token: token)
        XCTAssertEqual(cloudKit.buildRecord(for: recordID, token: token)?.recordID, recordID)
        XCTAssertEqual(delegate.received, [.stateUpdated(Data([1]))])
        XCTAssertEqual(delegate.payloadRequestCount, 1)

        await cloudKit.stop()

        await cloudKit.forward(.stateUpdated(Data([2])), token: token)
        XCTAssertNil(cloudKit.buildRecord(for: recordID, token: token))
        XCTAssertEqual(delegate.received, [.stateUpdated(Data([1]))])
        XCTAssertEqual(delegate.payloadRequestCount, 1)
    }

    func testRemoteWriteAndDeleteFailuresHoldCursorAndRetryFromSafeState() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        preferences.hasCompletedInitialSync = true
        let safe = Data([1])
        let candidate = Data([2])
        preferences.stateSerialization = safe
        let local = testPayload(title: "Keep until deletion persists")
        let incoming = testPayload(title: "Retry remote insert")
        try storage.upsertRemotePayload(local)
        try storage.upsertPendingChanges([.save(local.id)])
        for event: MemoCloudTransportEvent in [.fetchedRecords([incoming]), .fetchedDeletions([local.id])] {
            coreData.saveError = CocoaError(.fileWriteOutOfSpace)
            gated.fetchEvents = [.stateUpdated(candidate), event, .syncCompleted(Date())]
            await sync.syncNow()
            XCTAssertEqual(sync.syncState, .error(.syncError))
            XCTAssertEqual(preferences.stateSerialization, safe)
            XCTAssertNotNil(try storage.fetchPayload(id: local.id))
            XCTAssertNil(try storage.fetchPayload(id: incoming.id))
            XCTAssertEqual(try storage.fetchPendingChanges(), [.save(local.id)])
        }
        coreData.saveError = nil
        gated.fetchEvents = [.fetchedRecords([incoming]), .fetchedDeletions([local.id]), .stateUpdated(candidate)]
        await sync.syncNow()
        XCTAssertEqual(gated.startCursors, [safe, safe, safe])
        XCTAssertEqual(preferences.stateSerialization, candidate)
        XCTAssertNil(try storage.fetchPayload(id: local.id))
        XCTAssertNotNil(try storage.fetchPayload(id: incoming.id))
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
    }

    func testRemoteDeletionSaveFailureKeepsMemoAndOutboxWithoutRecordingReplayID() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        preferences.hasCompletedInitialSync = true
        let local = testPayload(title: "Keep until memo and outbox deletion persist together")
        try storage.upsertRemotePayload(local)
        try storage.upsertPendingChanges([.save(local.id)])
        var saveAttempts = 0
        coreData.beforeSave = { [context = coreData.context] in
            saveAttempts += 1
            if context.deletedObjects.contains(where: { $0 is PendingMemoSyncEntity }) {
                XCTAssertTrue(context.deletedObjects.contains { $0 is MemoEntity })
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        gated.fetchEvents = [.fetchedDeletions([local.id])]

        await sync.reconcileNow()

        XCTAssertEqual(saveAttempts, 1)
        XCTAssertEqual(sync.syncState, .error(.syncError))
        XCTAssertEqual(try storage.fetchPayload(id: local.id), local)
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(local.id)])
        XCTAssertFalse(preferences.appliedReplayDeletionIDs.contains(local.id))
    }

    func testBulkLocalChangesUseOneFilteredLookupAndScheduleLatestOperation() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let observedStorage = ObservedMemoSyncStorage(wrapping: storage, failFetchAll: false)
        let sync = makeService(transport: gated, storage: observedStorage)
        await sync.reconcileNow()
        let fullFetchesBeforeImport = observedStorage.fullOutboxFetchCount
        let repository = DefaultMemoRepository(coreDataManager: coreData) { change in
            sync.handleLocalChange(change)
        }
        let unrelated = UUID()
        try storage.upsertPendingChanges([.delete(unrelated)])
        let imported = (1...30).map { testPayload(title: "Imported \($0)").memo }
        let superseded = try XCTUnwrap(imported.first)
        let scheduled = expectation(description: "Bulk import outbox scheduled")
        gated.onSchedule = { scheduled.fulfill() }

        _ = try repository.upsert(memos: imported)
        try repository.delete(memo: superseded)
        await fulfillment(of: [scheduled], timeout: 2)

        XCTAssertEqual(observedStorage.fullOutboxFetchCount, fullFetchesBeforeImport)
        XCTAssertEqual(observedStorage.filteredOutboxFetches, [Set(imported.map(\.id))])
        let expected = imported.dropFirst().map { MemoCloudRecordChange.save($0.id) } + [.delete(superseded.id)]
        XCTAssertEqual(gated.scheduled.count, expected.count)
        XCTAssertEqual(Set(gated.scheduled), Set(expected))
    }

    func testReplayedDeletionPreservesRestoredMemoUntilCleanCursorCommit() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let failingStorage = ObservedMemoSyncStorage(wrapping: storage, failFetchAll: false)
        let sync = makeService(transport: gated, storage: failingStorage)
        let first = testPayload(title: "Restore after deletion")
        let second = testPayload(title: "Fail on first attempt")
        try storage.upsertRemotePayload(first)
        try storage.upsertRemotePayload(second)
        let safe = Data([1])
        let candidate = Data([2])
        preferences.stateSerialization = safe
        preferences.hasCompletedInitialSync = true
        failingStorage.failDeleteID = second.id
        gated.fetchEvents = [.fetchedDeletions([first.id, second.id]), .stateUpdated(candidate)]

        await sync.reconcileNow()

        XCTAssertNil(try storage.fetchPayload(id: first.id))
        XCTAssertNotNil(try storage.fetchPayload(id: second.id))
        XCTAssertEqual(sync.syncState, .error(.syncError))
        XCTAssertEqual(preferences.stateSerialization, safe)
        XCTAssertEqual(preferences.appliedReplayDeletionIDs, [first.id])

        let repository = DefaultMemoRepository(coreDataManager: coreData)
        _ = try repository.restore(memos: [first.memo], restoredAt: Date())
        let restored = try XCTUnwrap(storage.fetchPayload(id: first.id))
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(first.id)])
        failingStorage.failDeleteID = nil
        await sync.syncNow()

        XCTAssertEqual(gated.startCursors, [safe, safe])
        XCTAssertEqual(try storage.fetchPayload(id: first.id), restored)
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(first.id)])
        XCTAssertNil(try storage.fetchPayload(id: second.id))
        XCTAssertEqual(preferences.stateSerialization, candidate)
        XCTAssertTrue(preferences.appliedReplayDeletionIDs.isEmpty)

        let newCursor = Data([3])
        gated.fetchEvents = [.fetchedDeletions([first.id]), .stateUpdated(newCursor)]
        await sync.syncNow()

        XCTAssertNil(try storage.fetchPayload(id: first.id))
        XCTAssertTrue(try storage.fetchPendingChanges().isEmpty)
        XCTAssertEqual(preferences.stateSerialization, newCursor)
        XCTAssertTrue(preferences.appliedReplayDeletionIDs.isEmpty)
    }

    func testInterruptedAccountResetClearsStaleCursorAndEnqueuesInitialMerge() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated)
        let local = testPayload(title: "Existing local memo")
        try storage.upsertRemotePayload(local)
        let staleID = UUID()
        try storage.upsertPendingChanges([.delete(staleID)])
        preferences.stateSerialization = Data([1])
        preferences.lastSyncedAt = Date(timeIntervalSince1970: 100)
        preferences.hasCompletedInitialSync = true
        preferences.appliedReplayDeletionIDs = [staleID]
        preferences.pendingMetadataReset = .accountSwitch
        let gate = SyncTestGate()
        gated.fetchGate = gate

        let cycle = Task { await sync.reconcileNow() }
        await gate.waitForEntry()

        XCTAssertEqual(gated.startCursors, [nil])
        XCTAssertNil(preferences.pendingMetadataReset)
        XCTAssertNil(preferences.stateSerialization)
        XCTAssertNil(preferences.lastSyncedAt)
        XCTAssertFalse(preferences.hasCompletedInitialSync)
        XCTAssertTrue(preferences.appliedReplayDeletionIDs.isEmpty)
        XCTAssertEqual(try storage.fetchPendingChanges(), [.save(local.id)])

        gate.release()
        await cycle.value
        XCTAssertTrue(preferences.hasCompletedInitialSync)
        XCTAssertEqual(gated.scheduled, [.save(local.id)])
    }

    func testPrunedInitialSnapshotRequiresNewSnapshotBeforeRemoteDeletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var now = Date()
        let snapshots = FileMemoRecoverySnapshotStore(directoryURL: directory, now: { now })
        let gated = GatedMemoCloudSyncTransport()
        let sync = makeService(transport: gated, snapshotStore: snapshots)
        let local = testPayload(title: "Untouched local memo")
        try storage.upsertRemotePayload(local)
        let gate = SyncTestGate()
        gated.fetchGate = gate
        gated.fetchEvents = [.fetchedDeletions([local.id])]
        let cycle = Task { await sync.reconcileNow() }
        await gate.waitForEntry()

        do {
            let initial = try XCTUnwrap(snapshots.listSnapshots().first)
            XCTAssertEqual(initial.reason, .beforeInitialSync)
            for _ in 0..<20 {
                now += 1
                try snapshots.saveSnapshot(memos: [local.memo], reason: .beforeRestore)
            }
            let retained = try snapshots.listSnapshots()
            XCTAssertEqual(retained.count, 20)
            XCTAssertFalse(retained.contains { $0.id == initial.id })
            XCTAssertFalse(preferences.hasCompletedInitialSync)
            now += 1
        } catch {
            gate.release()
            await cycle.value
            throw error
        }

        gate.release()
        await cycle.value

        let replacement = try XCTUnwrap(snapshots.listSnapshots().first)
        XCTAssertEqual(replacement.reason, .beforeRemoteChange)
        XCTAssertEqual(try snapshots.loadMemos(for: replacement.id), [local.memo])
        XCTAssertNil(try storage.fetchPayload(id: local.id))
    }

    func testInitialLocalFetchFailurePreventsEngineStartAndInitialCompletion() async {
        let gated = GatedMemoCloudSyncTransport()
        let failingStorage = ObservedMemoSyncStorage(wrapping: storage)
        let sync = makeService(transport: gated, storage: failingStorage)
        await sync.reconcileNow()
        XCTAssertEqual(sync.syncState, .error(.syncError))
        XCTAssertTrue(gated.startCursors.isEmpty)
        XCTAssertFalse(preferences.hasCompletedInitialSync)
        failingStorage.failFetchAll = false
        await sync.syncNow()
        XCTAssertTrue(preferences.hasCompletedInitialSync)
    }

    func testInitialSnapshotProtectsOnlyUnchangedVersions() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let snapshots = RecordingSyncSnapshotStore()
        let sync = makeService(transport: gated, snapshotStore: snapshots)
        let localV1 = testPayload(title: "V1")
        let untouched = testPayload(title: "Unchanged")
        try storage.upsertRemotePayload(localV1)
        try storage.upsertRemotePayload(untouched)
        let gate = SyncTestGate()
        gated.fetchGate = gate
        var localV2 = localV1
        localV2.title = "V2"
        localV2.updatedAt += 10
        var remoteV3 = localV2
        remoteV3.title = "V3"
        remoteV3.updatedAt += 10
        gated.fetchEvents = [.fetchedDeletions([untouched.id]), .fetchedRecords([remoteV3])]
        let cycle = Task { await sync.reconcileNow() }
        await gate.waitForEntry()
        XCTAssertEqual(snapshots.captures.map(\.reason), [.beforeInitialSync])
        try storage.upsertRemotePayload(localV2)
        gate.release()
        await cycle.value

        XCTAssertEqual(snapshots.captures.map(\.reason), [.beforeInitialSync, .beforeRemoteChange])
        XCTAssertTrue(snapshots.captures[1].memos.contains(localV2.memo))
        XCTAssertEqual(try storage.fetchPayload(id: localV2.id)?.title, "V3")
    }

    func testMissingOrThrowingRecoverySnapshotDefersOverwriteAndDeletion() async throws {
        let gated = GatedMemoCloudSyncTransport()
        let snapshots = RecordingSyncSnapshotStore()
        let sync = makeService(transport: gated, snapshotStore: snapshots)
        preferences.hasCompletedInitialSync = true
        let safe = Data([1])
        preferences.stateSerialization = safe
        let local = testPayload(title: "Protected")
        try storage.upsertRemotePayload(local)
        var replacement = local
        replacement.title = "Overwrite"
        replacement.updatedAt += 100

        snapshots.saveBehavior = .returnNil
        gated.fetchEvents = [.fetchedRecords([replacement]), .stateUpdated(Data([2]))]
        await sync.reconcileNow()
        XCTAssertEqual(sync.syncState, .error(.syncError))
        XCTAssertEqual(try storage.fetchPayload(id: local.id), local)
        XCTAssertEqual(preferences.stateSerialization, safe)

        snapshots.saveBehavior = .throwError
        gated.fetchEvents = [.fetchedDeletions([local.id]), .stateUpdated(Data([3]))]
        await sync.syncNow()
        XCTAssertEqual(sync.syncState, .error(.syncError))
        XCTAssertEqual(try storage.fetchPayload(id: local.id), local)
        XCTAssertEqual(preferences.stateSerialization, safe)

        snapshots.saveBehavior = .save
        await sync.syncNow()
        XCTAssertNil(try storage.fetchPayload(id: local.id))
        XCTAssertEqual(preferences.stateSerialization, Data([3]))
        XCTAssertEqual(snapshots.captures.last?.memos, [local.memo])
    }

    private func makeService(
        transport: GatedMemoCloudSyncTransport,
        storage: (any MemoSyncStorage)? = nil,
        snapshotStore: (any MemoRecoverySnapshotStoring)? = nil
    ) -> MemoCloudSyncService {
        purchases.setEntitlement(.adFree)
        return MemoCloudSyncService(
            purchases: purchases,
            storage: storage ?? self.storage,
            transport: transport,
            preferences: preferences,
            snapshotStore: snapshotStore,
            startsAutomatically: false
        )
    }

    private func testPayload(title: String) -> SyncedMemoPayload {
        let date = Date(timeIntervalSince1970: 1_700_250_000)
        return .init(id: UUID(), characterName: "Jin", title: title, body: title, isPinned: false,
                     updatedAt: date, pinUpdatedAt: date, cloudSystemFields: Data([42]))
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

}

@MainActor
private final class SyncTestPurchases: AdRemovalPurchasing {
    private let subject = CurrentValueSubject<AdRemovalPurchaseState, Never>(AdRemovalPurchaseState(entitlement: .checking))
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
private final class FakeMemoCloudSyncTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?

    var accountStatusResult: MemoCloudAccountStatus = .available
    var cloudRecords: [UUID: SyncedMemoPayload] = [:]
    var deletedRecordIDs: Set<UUID> = []
    var sendError: Error?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var pendingChanges: [MemoCloudRecordChange] = []
    var scheduledHistory: [MemoCloudRecordChange] = []

    func accountStatus() async -> MemoCloudAccountStatus {
        accountStatusResult
    }

    func start(stateSerialization: Data?) async {
        startCount += 1
    }

    func stop() async {
        stopCount += 1
        pendingChanges.removeAll()
    }

    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {
        pendingChanges.append(contentsOf: changes)
        scheduledHistory.append(contentsOf: changes)
    }

    func fetchChanges() async throws {
        let records = Array(cloudRecords.values)
        if !records.isEmpty {
            await delegate?.transport(self, didReceive: .fetchedRecords(records))
        }
    }

    func sendChanges() async throws {
        if let sendError { throw sendError }
        let batch = pendingChanges
        pendingChanges.removeAll()

        var saved: [SyncedMemoPayload] = []
        var deleted: [UUID] = []

        for change in batch {
            switch change {
            case .save(let id):
                guard var payload = delegate?.transport(self, payloadForSaving: id) else { continue }
                payload.cloudSystemFields = Data("tag-\(id.uuidString)-\(payload.updatedAt.timeIntervalSince1970)".utf8)
                cloudRecords[id] = payload
                deletedRecordIDs.remove(id)
                saved.append(payload)
            case .delete(let id):
                guard delegate?.pendingRecordChanges(for: self)?.contains(.delete(id)) == true else { continue }
                cloudRecords.removeValue(forKey: id)
                deletedRecordIDs.insert(id)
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

    func deliverRemoteChanges(records: [SyncedMemoPayload], deletions: [UUID]) async {
        for record in records {
            cloudRecords[record.id] = record
        }
        for id in deletions {
            cloudRecords.removeValue(forKey: id)
        }
        if !records.isEmpty {
            await delegate?.transport(self, didReceive: .fetchedRecords(records))
        }
        if !deletions.isEmpty {
            await delegate?.transport(self, didReceive: .fetchedDeletions(deletions))
        }
    }

    func deliverEvent(_ event: MemoCloudTransportEvent) async {
        await delegate?.transport(self, didReceive: event)
    }
}

@MainActor
private final class SyncTestCharacters: CharacterSelectable {
    var filteredCharacters: [Character] = []
    var characterImages: [String: UIImage] = [:]
    var filteredCharactersPublisher: AnyPublisher<[Character], Never> { Just([]).eraseToAnyPublisher() }
    var characterImagesPublisher: AnyPublisher<[String: UIImage], Never> { Just([:]).eraseToAnyPublisher() }
    func filter(by keyword: String) {}
    func resetFilter() {}
    func loadImage(for character: Character) {}
    func image(for key: String) -> UIImage? { nil }
}

@MainActor
private final class SyncTestGate {
    private var blocked: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func enter() async {
        await withCheckedContinuation { continuation in
            blocked = continuation
            observer?.resume()
            observer = nil
        }
    }

    func waitForEntry() async {
        guard blocked == nil else { return }
        await withCheckedContinuation { observer = $0 }
    }

    func release() {
        blocked?.resume()
        blocked = nil
    }
}

@MainActor
private final class GatedMemoCloudSyncTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?
    var accountGate: SyncTestGate?
    var startGate: SyncTestGate?
    var fetchGate: SyncTestGate?
    var sendGate: SyncTestGate?
    var fetchEvents: [MemoCloudTransportEvent] = []
    var sendEvents: [MemoCloudTransportEvent] = []
    var acknowledgedSaveID: UUID?
    var acknowledgedSystemFields: Data?
    private(set) var uploadedPayload: SyncedMemoPayload?
    private(set) var startCursors: [Data?] = []
    private(set) var fetchCount = 0
    private(set) var sendCount = 0
    private(set) var stopCount = 0
    private(set) var zoneRecreates = 0
    private(set) var scheduled: [MemoCloudRecordChange] = []
    var onSchedule: (() -> Void)?

    func accountStatus() async -> MemoCloudAccountStatus {
        await accountGate?.enter()
        return .available
    }

    func start(stateSerialization: Data?) async {
        startCursors.append(stateSerialization)
        await startGate?.enter()
    }

    func stop() async { stopCount += 1 }
    func recreateZone() { zoneRecreates += 1 }

    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {
        scheduled.append(contentsOf: changes)
        onSchedule?()
    }

    func fetchChanges() async throws {
        fetchCount += 1
        await deliver(.fetchStarted)
        await fetchGate?.enter()
        for event in fetchEvents { await deliver(event) }
        await deliver(.fetchFinished)
    }

    func sendChanges() async throws {
        sendCount += 1
        await deliver(.sendStarted)
        await sendGate?.enter()
        if let id = acknowledgedSaveID, scheduled.contains(.save(id)),
           var payload = delegate?.transport(self, payloadForSaving: id) {
            uploadedPayload = payload
            payload.cloudSystemFields = acknowledgedSystemFields
            await deliver(.savedRecords([payload]))
        }
        for event in sendEvents { await deliver(event) }
    }

    func deliver(_ event: MemoCloudTransportEvent) async {
        await delegate?.transport(self, didReceive: event)
    }
}

private final class RecordingSyncSnapshotStore: MemoRecoverySnapshotStoring {
    enum SaveBehavior { case save, returnNil, throwError }

    var saveBehavior = SaveBehavior.save
    private(set) var captures: [(reason: MemoRecoverySnapshotReason, memos: [Memo])] = []
    private var summaries: [MemoRecoverySnapshotSummary] = []

    func saveSnapshot(memos: [Memo], reason: MemoRecoverySnapshotReason, createdAt: Date?) throws -> MemoRecoverySnapshotSummary? {
        switch saveBehavior {
        case .save:
            captures.append((reason, memos))
            let summary = MemoRecoverySnapshotSummary(id: UUID(), createdAt: createdAt ?? Date(), reason: reason,
                                                       memoCount: memos.count, fileName: "test")
            summaries.append(summary)
            return summary
        case .returnNil:
            return nil
        case .throwError:
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }

    func listSnapshots() throws -> [MemoRecoverySnapshotSummary] { summaries }
    func loadMemos(for snapshotID: UUID) throws -> [Memo] { [] }
    func prune(now: Date) throws {}
}

@MainActor
private final class ObservedMemoSyncStorage: MemoSyncStorage {
    let wrapped: CoreDataMemoSyncStorage
    var failFetchAll: Bool
    var failDeleteID: UUID?
    private(set) var fullOutboxFetchCount = 0
    private(set) var filteredOutboxFetches: [Set<UUID>] = []

    init(wrapping storage: CoreDataMemoSyncStorage, failFetchAll: Bool = true) {
        wrapped = storage
        self.failFetchAll = failFetchAll
    }

    func fetchAllPayloads() throws -> [SyncedMemoPayload] {
        if failFetchAll { throw CocoaError(.fileReadUnknown) }
        return try wrapped.fetchAllPayloads()
    }

    func fetchPayload(id: UUID) throws -> SyncedMemoPayload? { try wrapped.fetchPayload(id: id) }
    func upsertRemotePayload(_ payload: SyncedMemoPayload) throws { try wrapped.upsertRemotePayload(payload) }
    func deleteLocalMemo(id: UUID) throws -> Bool {
        try wrapped.deleteLocalMemo(id: id)
    }
    func applyRemoteDeletion(id: UUID) throws -> Bool {
        if id == failDeleteID { throw CocoaError(.fileWriteUnknown) }
        return try wrapped.applyRemoteDeletion(id: id)
    }
    func updateCloudSystemFields(_ data: Data?, for id: UUID) throws { try wrapped.updateCloudSystemFields(data, for: id) }
    func clearAllCloudSystemFields() throws { try wrapped.clearAllCloudSystemFields() }
    func fetchPendingChanges() throws -> [MemoCloudRecordChange] {
        fullOutboxFetchCount += 1
        return try wrapped.fetchPendingChanges()
    }

    func fetchPendingChanges(ids: Set<UUID>) throws -> [MemoCloudRecordChange] {
        filteredOutboxFetches.append(ids)
        return try wrapped.fetchPendingChanges(ids: ids)
    }
    func hasPendingChange(_ change: MemoCloudRecordChange) throws -> Bool { try wrapped.hasPendingChange(change) }
    func upsertPendingChanges(_ changes: [MemoCloudRecordChange]) throws { try wrapped.upsertPendingChanges(changes) }
    func removePendingChanges(ids: [UUID], matching operation: MemoCloudPendingOperation?) throws {
        try wrapped.removePendingChanges(ids: ids, matching: operation)
    }
    func clearAllPendingChanges() throws { try wrapped.clearAllPendingChanges() }
}

@MainActor
private final class RecordingCloudKitDelegate: MemoCloudSyncTransportDelegate {
    private(set) var received: [MemoCloudTransportEvent] = []
    private(set) var payloadRequestCount = 0
    var payload: SyncedMemoPayload?

    func pendingRecordChanges(for transport: any MemoCloudSyncTransport) -> Set<MemoCloudRecordChange>? {
        []
    }

    func transport(_ transport: any MemoCloudSyncTransport, payloadForSaving id: UUID) -> SyncedMemoPayload? {
        payloadRequestCount += 1
        return payload
    }

    func transport(_ transport: any MemoCloudSyncTransport, didReceive event: MemoCloudTransportEvent) async {
        received.append(event)
    }
}

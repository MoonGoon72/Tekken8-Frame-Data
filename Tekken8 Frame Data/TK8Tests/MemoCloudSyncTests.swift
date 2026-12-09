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
        XCTAssertTrue(preferences.pendingSaveIDs.contains(memoID))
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
        XCTAssertTrue(preferences.pendingSaveIDs.contains(saved.id), "Merged winner must push back to cloud")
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
        XCTAssertTrue(preferences.pendingDeleteIDs.contains(memo.id))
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
        XCTAssertTrue(preferences.pendingDeleteIDs.isEmpty)
    }

    func testAccountSignOutAndAccountSwitchPreserveLocalMemosAndResetMetadata() async throws {
        let repo = DefaultMemoRepository(coreDataManager: coreData) { [weak service] change in
            service?.handleLocalChange(change)
        }
        let memo = try repo.save(character: "Nina", title: "Hayashida", body: "Hayashida\nStep", isPinned: false)

        purchases.setEntitlement(.adFree)
        await service.reconcileNow()
        await transport.deliverEvent(.stateUpdated(Data("token-account-A".utf8)))
        preferences.pendingDeleteIDs = [UUID()]
        XCTAssertNotNil(preferences.stateSerialization)
        XCTAssertNotNil(try storage.fetchPayload(id: memo.id)?.cloudSystemFields)

        // Sign out preserves local memos and pauses sync.
        await transport.deliverEvent(.accountChanged(.signOut))
        XCTAssertEqual(service.syncState, .accountUnavailable(.noAccount))
        XCTAssertEqual(try repo.fetchMemos().map(\.id), [memo.id])

        // Account switch preserves local memos, wipes Account A metadata/deletes, and syncs fresh with Account B.
        transport.cloudRecords.removeAll()
        await transport.deliverEvent(.accountChanged(.switchAccounts))
        XCTAssertNil(preferences.stateSerialization)
        XCTAssertTrue(preferences.pendingDeleteIDs.isEmpty)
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

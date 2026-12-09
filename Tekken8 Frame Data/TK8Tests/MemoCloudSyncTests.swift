import Combine
import Foundation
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
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var pendingChanges: [MemoCloudRecordChange] = []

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
    }

    func fetchChanges() async throws {
        let records = Array(cloudRecords.values)
        if !records.isEmpty {
            await delegate?.transport(self, didReceive: .fetchedRecords(records))
        }
    }

    func sendChanges() async throws {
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
}

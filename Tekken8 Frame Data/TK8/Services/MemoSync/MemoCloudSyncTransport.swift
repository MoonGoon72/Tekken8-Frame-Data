import CloudKit
import Foundation

@MainActor
protocol MemoCloudSyncTransportDelegate: AnyObject {
    func transport(_ transport: any MemoCloudSyncTransport, payloadForSaving id: UUID) -> SyncedMemoPayload?
    func transport(_ transport: any MemoCloudSyncTransport, didReceive event: MemoCloudTransportEvent) async
}

@MainActor
protocol MemoCloudSyncTransport: AnyObject {
    var delegate: (any MemoCloudSyncTransportDelegate)? { get set }
    func accountStatus() async -> MemoCloudAccountStatus
    func start(stateSerialization: Data?) async
    func stop() async
    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async
    func fetchChanges() async throws
    func sendChanges() async throws
}

/// XCTest 호스트에서 실제 CloudKit 컨테이너에 접근하지 않도록 격리하는 NoOp 전송 어댑터.
@MainActor
final class NoOpMemoCloudSyncTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?
    func accountStatus() async -> MemoCloudAccountStatus { .noAccount }
    func start(stateSerialization: Data?) async {}
    func stop() async {}
    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {}
    func fetchChanges() async throws {}
    func sendChanges() async throws {}
}

/// iOS 17+ `CKSyncEngine`을 감싸는 단일 CloudKit 전송 경계.
/// `CKContainer`와 `CKSyncEngine`은 `accountStatus()` 또는 `start(...)` 호출 시점에만 지연 생성한다.
@MainActor
final class CloudKitMemoSyncTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?

    private let containerIdentifier: String
    private let zoneID: CKRecordZone.ID
    private var container: CKContainer?
    private var engine: CKSyncEngine?
    private var engineDelegate: EngineDelegate?

    init(
        containerIdentifier: String = MemoCloudSyncContainerConfig.containerIdentifier,
        zoneName: String = MemoCloudSyncContainerConfig.zoneName
    ) {
        self.containerIdentifier = containerIdentifier
        self.zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    func accountStatus() async -> MemoCloudAccountStatus {
        let container = resolveContainer()
        do {
            switch try await container.accountStatus() {
            case .available:
                return .available
            case .noAccount:
                return .noAccount
            case .restricted:
                return .restricted
            case .temporarilyUnavailable:
                return .temporarilyUnavailable
            case .couldNotDetermine:
                return .couldNotDetermine
            @unknown default:
                return .couldNotDetermine
            }
        } catch {
            return .couldNotDetermine
        }
    }

    func start(stateSerialization: Data?) async {
        guard engine == nil else { return }
        let container = resolveContainer()
        let decodedState: CKSyncEngine.State.Serialization? = stateSerialization.flatMap {
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
        }
        let bridge = EngineDelegate(transport: self)
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: decodedState,
            delegate: bridge
        )
        let syncEngine = CKSyncEngine(configuration)
        engineDelegate = bridge
        engine = syncEngine

        if decodedState == nil {
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
    }

    func stop() async {
        engine = nil
        engineDelegate = nil
    }

    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {
        guard let engine, !changes.isEmpty else { return }
        let pending: [CKSyncEngine.PendingRecordZoneChange] = changes.map { change in
            switch change {
            case .save(let id):
                return .saveRecord(recordID(for: id))
            case .delete(let id):
                return .deleteRecord(recordID(for: id))
            }
        }
        engine.state.add(pendingRecordZoneChanges: pending)
    }

    func fetchChanges() async throws {
        guard let engine else { return }
        do {
            try await engine.fetchChanges()
        } catch {
            throw MemoCloudSyncError.failure(Self.mapFailureCode(from: error))
        }
    }

    func sendChanges() async throws {
        guard let engine else { return }
        do {
            try await engine.sendChanges()
        } catch {
            throw MemoCloudSyncError.failure(Self.mapFailureCode(from: error))
        }
    }

    // MARK: - Private helpers

    private func resolveContainer() -> CKContainer {
        if let container { return container }
        let created = CKContainer(identifier: containerIdentifier)
        container = created
        return created
    }

    private func recordID(for id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.uuidString, zoneID: zoneID)
    }

    fileprivate func buildRecord(for recordID: CKRecord.ID) -> CKRecord? {
        guard let uuid = UUID(uuidString: recordID.recordName),
              let payload = delegate?.transport(self, payloadForSaving: uuid) else {
            return nil
        }
        return Self.makeCKRecord(from: payload, recordID: recordID)
    }

    fileprivate func forward(_ event: MemoCloudTransportEvent) async {
        await delegate?.transport(self, didReceive: event)
    }

    nonisolated static func makeCKRecord(from payload: SyncedMemoPayload, recordID: CKRecord.ID) -> CKRecord {
        let record: CKRecord
        if let systemFields = payload.cloudSystemFields,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) {
            unarchiver.requiresSecureCoding = true
            record = CKRecord(coder: unarchiver) ?? CKRecord(recordType: MemoCloudSyncContainerConfig.recordType, recordID: recordID)
            unarchiver.finishDecoding()
        } else {
            record = CKRecord(recordType: MemoCloudSyncContainerConfig.recordType, recordID: recordID)
        }
        record[FieldKey.characterName] = payload.characterName as CKRecordValue
        record[FieldKey.title] = payload.title as CKRecordValue
        record[FieldKey.body] = payload.body as CKRecordValue
        record[FieldKey.isPinned] = NSNumber(value: payload.isPinned ? 1 : 0)
        record[FieldKey.updatedAt] = payload.updatedAt as CKRecordValue
        record[FieldKey.pinUpdatedAt] = payload.pinUpdatedAt as CKRecordValue?
        return record
    }

    nonisolated static func makePayload(from record: CKRecord) -> SyncedMemoPayload? {
        guard record.recordType == MemoCloudSyncContainerConfig.recordType,
              let id = UUID(uuidString: record.recordID.recordName) else {
            return nil
        }
        let characterName = record[FieldKey.characterName] as? String ?? "common"
        let title = record[FieldKey.title] as? String ?? ""
        let body = record[FieldKey.body] as? String ?? ""
        let isPinnedNumber = record[FieldKey.isPinned] as? NSNumber
        let isPinned = (isPinnedNumber?.intValue ?? 0) != 0
        let updatedAt = record[FieldKey.updatedAt] as? Date ?? record.modificationDate ?? Date()
        let pinUpdatedAt = record[FieldKey.pinUpdatedAt] as? Date
        return SyncedMemoPayload(
            id: id,
            characterName: characterName,
            title: title,
            body: body,
            isPinned: isPinned,
            updatedAt: updatedAt,
            pinUpdatedAt: pinUpdatedAt,
            cloudSystemFields: encodeSystemFields(of: record)
        )
    }

    nonisolated static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    nonisolated static func mapFailureCode(from error: Error) -> MemoCloudSyncFailureCode {
        if let syncError = error as? MemoCloudSyncError, case .failure(let code) = syncError {
            return code
        }
        guard let ckError = error as? CKError else { return .syncError }
        switch ckError.code {
        case .notAuthenticated:
            return .noAccount
        case .quotaExceeded:
            return .quotaExceeded
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited:
            return .network
        default:
            return .syncError
        }
    }

    private enum FieldKey {
        static let characterName = "characterName"
        static let title = "title"
        static let body = "body"
        static let isPinned = "isPinned"
        static let updatedAt = "updatedAt"
        static let pinUpdatedAt = "pinUpdatedAt"
    }
}

private final class EngineDelegate: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    private weak var transport: CloudKitMemoSyncTransport?

    init(transport: CloudKitMemoSyncTransport) {
        self.transport = transport
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        let mappedEvents = Self.mapEvents(from: event)
        guard !mappedEvents.isEmpty else { return }
        Task { @MainActor [weak transport] in
            guard let transport else { return }
            for mapped in mappedEvents {
                await transport.forward(mapped)
            }
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !changes.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { [weak transport] recordID in
            await MainActor.run {
                transport?.buildRecord(for: recordID)
            }
        }
    }

    private static func mapEvents(from event: CKSyncEngine.Event) -> [MemoCloudTransportEvent] {
        switch event {
        case .stateUpdate(let update):
            guard let data = try? JSONEncoder().encode(update.stateSerialization) else { return [] }
            return [.stateUpdated(data)]

        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                return [.accountChanged(.signIn)]
            case .signOut:
                return [.accountChanged(.signOut)]
            case .switchAccounts:
                return [.accountChanged(.switchAccounts)]
            @unknown default:
                return []
            }

        case .fetchedRecordZoneChanges(let fetched):
            var result: [MemoCloudTransportEvent] = []
            let payloads = fetched.modifications.compactMap { CloudKitMemoSyncTransport.makePayload(from: $0.record) }
            if !payloads.isEmpty {
                result.append(.fetchedRecords(payloads))
            }
            let deletedIDs = fetched.deletions.compactMap { deletion -> UUID? in
                guard deletion.recordType == MemoCloudSyncContainerConfig.recordType else { return nil }
                return UUID(uuidString: deletion.recordID.recordName)
            }
            if !deletedIDs.isEmpty {
                result.append(.fetchedDeletions(deletedIDs))
            }
            return result

        case .sentRecordZoneChanges(let sent):
            var result: [MemoCloudTransportEvent] = []
            let saved = sent.savedRecords.compactMap(CloudKitMemoSyncTransport.makePayload(from:))
            if !saved.isEmpty {
                result.append(.savedRecords(saved))
            }
            let deleted = sent.deletedRecordIDs.compactMap { UUID(uuidString: $0.recordName) }
            if !deleted.isEmpty {
                result.append(.deletedRecords(deleted))
            }
            let failures = sent.failedRecordSaves.compactMap { failure -> MemoCloudRecordSaveFailure? in
                guard let id = UUID(uuidString: failure.record.recordID.recordName) else { return nil }
                let serverPayload = failure.error.serverRecord.flatMap(CloudKitMemoSyncTransport.makePayload(from:))
                return MemoCloudRecordSaveFailure(
                    id: id,
                    serverRecord: serverPayload,
                    failureCode: CloudKitMemoSyncTransport.mapFailureCode(from: failure.error)
                )
            }
            if !failures.isEmpty {
                result.append(.failedRecordSaves(failures))
            }
            return result

        case .didFetchChanges, .didSendChanges:
            return [.syncCompleted(Date())]

        case .fetchedDatabaseChanges, .sentDatabaseChanges,
             .willFetchChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges,
             .willSendChanges:
            return []

        @unknown default:
            return []
        }
    }
}

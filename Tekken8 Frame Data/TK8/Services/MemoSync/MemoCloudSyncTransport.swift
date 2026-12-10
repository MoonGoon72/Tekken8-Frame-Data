import CloudKit
import Foundation

@MainActor
protocol MemoCloudSyncTransportDelegate: AnyObject {
    func pendingRecordChanges(for transport: any MemoCloudSyncTransport) -> Set<MemoCloudRecordChange>?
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
    func recreateZone()
    func fetchChanges() async throws
    func sendChanges() async throws
}

extension MemoCloudSyncTransport {
    func recreateZone() {}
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

fileprivate enum MemoCloudEngineOperation {
    case fetch
    case send
}

/// iOS 17+ `CKSyncEngine`을 감싸는 단일 CloudKit 전송 경계.
/// `CKContainer`와 `CKSyncEngine`은 `accountStatus()` 또는 `start(...)` 호출 시점에만 지연 생성한다.
@MainActor
final class CloudKitMemoSyncTransport: MemoCloudSyncTransport {
    weak var delegate: (any MemoCloudSyncTransportDelegate)?

    private let containerIdentifier: String
    fileprivate let zoneID: CKRecordZone.ID
    private var container: CKContainer?
    private var engine: CKSyncEngine?
    private var engineDelegate: EngineDelegate?
    private var activeEngineToken: UUID?
    private var isChangingAccount = false
    private var explicitOperation: ExplicitOperation?

    private struct ExplicitOperation {
        let kind: MemoCloudEngineOperation
        let token: UUID
        var completedAt: Date?
    }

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
        let token = activateToken()
        let bridge = EngineDelegate(transport: self, token: token)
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
        activeEngineToken = nil
        explicitOperation = nil
        let stoppedEngine = engine
        await stoppedEngine?.cancelOperations()
        if engine === stoppedEngine {
            engine = nil
            engineDelegate = nil
        }
    }

    func recreateZone() {
        guard activeEngineToken != nil, !isChangingAccount else { return }
        engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    func schedulePendingChanges(_ changes: [MemoCloudRecordChange]) async {
        guard activeEngineToken != nil, let engine, !isChangingAccount, !changes.isEmpty else { return }
        let pending: [CKSyncEngine.PendingRecordZoneChange] = changes.map { change in
            switch change {
            case .save(let id):
                return .saveRecord(recordID(for: id))
            case .delete(let id):
                return .deleteRecord(recordID(for: id))
            }
        }
        let opposites: [CKSyncEngine.PendingRecordZoneChange] = changes.map { change in
            switch change {
            case .save(let id): return .deleteRecord(recordID(for: id))
            case .delete(let id): return .saveRecord(recordID(for: id))
            }
        }
        engine.state.remove(pendingRecordZoneChanges: opposites)
        engine.state.add(pendingRecordZoneChanges: pending)
    }

    func fetchChanges() async throws {
        try await run(.fetch) { try await $0.fetchChanges() }
    }

    func sendChanges() async throws {
        try await run(.send) { try await $0.sendChanges() }
    }

    private func run(_ kind: MemoCloudEngineOperation, operation: (CKSyncEngine) async throws -> Void) async throws {
        guard let engine, let token = activeEngineToken, isActive(token: token), explicitOperation == nil else {
            throw MemoCloudSyncError.failure(.syncError)
        }
        explicitOperation = ExplicitOperation(kind: kind, token: token)
        defer {
            if explicitOperation?.token == token { explicitOperation = nil }
        }
        do {
            try await operation(engine)
            guard isActive(token: token) else { throw CancellationError() }
            if let date = explicitOperation?.completedAt {
                await forward(.syncCompleted(date), token: token)
            }
        } catch {
            throw MemoCloudSyncError.failure(Self.mapFailureCode(from: error))
        }
    }

    fileprivate func complete(_ kind: MemoCloudEngineOperation, at date: Date, token: UUID) async {
        guard isActive(token: token) else { return }
        // A manual operation can still throw after its final delegate event.
        if explicitOperation?.kind == kind {
            explicitOperation?.completedAt = date
        } else {
            await forward(.syncCompleted(date), token: token)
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

    func activateTokenForTesting() -> UUID {
        activateToken()
    }

    private func activateToken() -> UUID {
        let token = UUID()
        activeEngineToken = token
        isChangingAccount = false
        return token
    }

    fileprivate func isActive(token: UUID) -> Bool {
        activeEngineToken == token && !isChangingAccount
    }

    func buildRecord(for recordID: CKRecord.ID, token: UUID) -> CKRecord? {
        guard isActive(token: token), recordID.zoneID == zoneID, let uuid = UUID(uuidString: recordID.recordName),
              let payload = delegate?.transport(self, payloadForSaving: uuid) else {
            return nil
        }
        return Self.makeCKRecord(from: payload, recordID: recordID)
    }

    func forward(_ event: MemoCloudTransportEvent, token: UUID) async {
        guard isActive(token: token) else { return }
        await delegate?.transport(self, didReceive: event)
    }

    fileprivate func deferAccountChange(_ reason: MemoCloudAccountChangeReason, token: UUID) {
        guard isActive(token: token) else { return }
        isChangingAccount = reason != .signIn
        Task { @MainActor [weak self] in
            guard let self, activeEngineToken == token else { return }
            await delegate?.transport(self, didReceive: .accountChanged(reason))
        }
    }

    fileprivate func pendingRecordChanges(token: UUID) -> Set<MemoCloudRecordChange>? {
        guard isActive(token: token) else { return nil }
        return delegate?.pendingRecordChanges(for: self)
    }

    nonisolated static func mapDeleteResult(id: UUID, error: CKError) -> MemoCloudTransportEvent {
        switch error.code {
        case .unknownItem, .zoneNotFound:
            return .deletedRecords([id])
        default:
            return .failedRecordDeletes([.init(id: id, failureCode: mapFailureCode(from: error))])
        }
    }

    nonisolated static func mapFetchZoneError(_ error: CKError) -> MemoCloudTransportEvent {
        switch error.code {
        case .userDeletedZone: return .zoneDeleted(.purged)
        case .zoneNotFound: return .zoneDeleted(.deleted)
        default: return .syncFailed(mapFailureCode(from: error))
        }
    }

    nonisolated static func mapSaveFailure(id: UUID, error: CKError) -> MemoCloudRecordSaveFailure {
        let kind: MemoCloudRecordSaveFailureKind
        switch error.code {
        case .zoneNotFound: kind = .zoneNotFound
        case .userDeletedZone: kind = .userDeletedZone
        case .serverRecordChanged: kind = .serverRecordChanged
        default: kind = .other
        }
        return MemoCloudRecordSaveFailure(
            id: id,
            serverRecord: error.code == .serverRecordChanged ? error.serverRecord.flatMap(makePayload(from:)) : nil,
            failureCode: mapFailureCode(from: error),
            kind: kind
        )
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

@MainActor
private final class EngineDelegate: CKSyncEngineDelegate {
    private weak var transport: CloudKitMemoSyncTransport?
    private let token: UUID
    private var fetchFailed = false
    private var sendFailed = false

    init(transport: CloudKitMemoSyncTransport, token: UUID) {
        self.transport = transport
        self.token = token
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard let transport, transport.isActive(token: token) else { return }
        // Account recovery can stop and restart the engine. Leave the delegate
        // callback before invoking any of those operations.
        if case .accountChange(let change) = event {
            switch change.changeType {
            case .signIn: transport.deferAccountChange(.signIn, token: token)
            case .signOut: transport.deferAccountChange(.signOut, token: token)
            case .switchAccounts: transport.deferAccountChange(.switchAccounts, token: token)
            @unknown default: break
            }
            return
        }

        for mapped in mapEvents(from: event, zoneID: transport.zoneID) {
            await transport.forward(mapped, token: token)
        }
        switch event {
        case .didFetchChanges where !fetchFailed:
            await transport.complete(.fetch, at: Date(), token: token)
        case .didSendChanges where !sendFailed:
            await transport.complete(.send, at: Date(), token: token)
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard let transport, let outbox = transport.pendingRecordChanges(token: token) else { return nil }
        let scoped = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        var eligible: [CKSyncEngine.PendingRecordZoneChange] = []
        var stale: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in scoped {
            let operation: MemoCloudRecordChange
            switch change {
            case .saveRecord(let id):
                guard id.zoneID == transport.zoneID, let uuid = UUID(uuidString: id.recordName) else { continue }
                operation = .save(uuid)
            case .deleteRecord(let id):
                guard id.zoneID == transport.zoneID, let uuid = UUID(uuidString: id.recordName) else { continue }
                operation = .delete(uuid)
            @unknown default:
                continue
            }
            if outbox.contains(operation) {
                eligible.append(change)
            } else {
                stale.append(change)
            }
        }
        if !stale.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: stale) }
        guard !eligible.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: eligible) { [weak transport, token] recordID in
            await transport?.buildRecord(for: recordID, token: token)
        }
    }

    private func mapEvents(from event: CKSyncEngine.Event, zoneID: CKRecordZone.ID) -> [MemoCloudTransportEvent] {
        switch event {
        case .stateUpdate(let update):
            guard let data = try? JSONEncoder().encode(update.stateSerialization) else { return [] }
            return [.stateUpdated(data)]

        case .fetchedDatabaseChanges(let fetched):
            return fetched.deletions.filter { $0.zoneID == zoneID }.compactMap { deletion in
                switch deletion.reason {
                case .purged: return .zoneDeleted(.purged)
                case .deleted: return .zoneDeleted(.deleted)
                case .encryptedDataReset: return .zoneDeleted(.encryptedDataReset)
                @unknown default: return .zoneDeleted(.purged)
                }
            }

        case .fetchedRecordZoneChanges(let fetched):
            var result: [MemoCloudTransportEvent] = []
            let payloads = fetched.modifications.filter { $0.record.recordID.zoneID == zoneID }
                .compactMap { CloudKitMemoSyncTransport.makePayload(from: $0.record) }
            if !payloads.isEmpty {
                result.append(.fetchedRecords(payloads))
            }
            let deletedIDs = fetched.deletions.compactMap { deletion -> UUID? in
                guard deletion.recordID.zoneID == zoneID,
                      deletion.recordType == MemoCloudSyncContainerConfig.recordType else { return nil }
                return UUID(uuidString: deletion.recordID.recordName)
            }
            if !deletedIDs.isEmpty {
                result.append(.fetchedDeletions(deletedIDs))
            }
            return result

        case .sentRecordZoneChanges(let sent):
            var result: [MemoCloudTransportEvent] = []
            let failures = sent.failedRecordSaves.compactMap { failure -> MemoCloudRecordSaveFailure? in
                guard failure.record.recordID.zoneID == zoneID,
                      let id = UUID(uuidString: failure.record.recordID.recordName) else { return nil }
                return CloudKitMemoSyncTransport.mapSaveFailure(id: id, error: failure.error)
            }
            if failures.contains(where: { $0.serverRecord == nil }) {
                sendFailed = true
            }
            // A user purge invalidates all metadata from this engine, including
            // any acknowledgements returned in the same batch.
            if failures.contains(where: { $0.kind == .userDeletedZone }) {
                return [.failedRecordSaves(failures)]
            }
            let purgedDeletes = sent.failedRecordDeletes.compactMap { recordID, error -> MemoCloudRecordDeleteFailure? in
                guard recordID.zoneID == zoneID, error.code == .userDeletedZone,
                      let id = UUID(uuidString: recordID.recordName) else { return nil }
                return .init(id: id, failureCode: CloudKitMemoSyncTransport.mapFailureCode(from: error))
            }
            if !purgedDeletes.isEmpty {
                sendFailed = true
                return [.failedRecordDeletes(purgedDeletes), .zoneDeleted(.purged)]
            }
            let saved = sent.savedRecords.filter { $0.recordID.zoneID == zoneID }
                .compactMap(CloudKitMemoSyncTransport.makePayload(from:))
            if !saved.isEmpty {
                result.append(.savedRecords(saved))
            }
            let deleted = sent.deletedRecordIDs.filter { $0.zoneID == zoneID }
                .compactMap { UUID(uuidString: $0.recordName) }
            if !deleted.isEmpty {
                result.append(.deletedRecords(deleted))
            }
            for (recordID, error) in sent.failedRecordDeletes where recordID.zoneID == zoneID {
                guard let id = UUID(uuidString: recordID.recordName) else { continue }
                let outcome = CloudKitMemoSyncTransport.mapDeleteResult(id: id, error: error)
                if case .failedRecordDeletes = outcome { sendFailed = true }
                result.append(outcome)
            }
            if !failures.isEmpty {
                result.append(.failedRecordSaves(failures))
            }
            return result

        case .sentDatabaseChanges(let sent):
            guard let error = sent.failedZoneSaves.first(where: { $0.zone.zoneID == zoneID })?.error
                ?? sent.failedZoneDeletes[zoneID] else { return [] }
            sendFailed = true
            if error.code == .userDeletedZone { return [.zoneDeleted(.purged)] }
            return [.syncFailed(CloudKitMemoSyncTransport.mapFailureCode(from: error))]

        case .willFetchChanges:
            fetchFailed = false
            return [.fetchStarted]
        case .didFetchRecordZoneChanges(let fetched):
            guard fetched.zoneID == zoneID, let error = fetched.error else { return [] }
            fetchFailed = true
            return [CloudKitMemoSyncTransport.mapFetchZoneError(error)]
        case .didFetchChanges:
            return [.fetchFinished]

        case .willSendChanges:
            sendFailed = false
            return [.sendStarted]
        case .didSendChanges, .accountChange, .willFetchRecordZoneChanges:
            return []

        @unknown default:
            return []
        }
    }
}

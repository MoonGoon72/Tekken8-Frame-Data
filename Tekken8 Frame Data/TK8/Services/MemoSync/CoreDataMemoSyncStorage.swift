import CoreData
import Foundation

@MainActor
protocol MemoSyncStorage {
    func fetchPendingChanges() throws -> [MemoCloudRecordChange]
    func fetchPendingChanges(ids: Set<UUID>) throws -> [MemoCloudRecordChange]
    func hasPendingChange(_ change: MemoCloudRecordChange) throws -> Bool
    func upsertPendingChanges(_ changes: [MemoCloudRecordChange]) throws
    func removePendingChanges(ids: [UUID], matching operation: MemoCloudPendingOperation?) throws
    func clearAllPendingChanges() throws
    func fetchAllPayloads() throws -> [SyncedMemoPayload]
    func fetchPayload(id: UUID) throws -> SyncedMemoPayload?
    func upsertRemotePayload(_ payload: SyncedMemoPayload) throws
    func deleteLocalMemo(id: UUID) throws -> Bool
    func applyRemoteDeletion(id: UUID) throws -> Bool
    func updateCloudSystemFields(_ data: Data?, for id: UUID) throws
    func clearAllCloudSystemFields() throws
}

extension MemoSyncStorage {
    func applyRemoteDeletion(id: UUID) throws -> Bool {
        let didDeleteMemo = try deleteLocalMemo(id: id)
        try removePendingChanges(ids: [id], matching: nil)
        return didDeleteMemo
    }

    func fetchPendingChanges(ids: Set<UUID>) throws -> [MemoCloudRecordChange] {
        guard !ids.isEmpty else { return [] }
        return try fetchPendingChanges().filter { ids.contains($0.id) }
    }
}

@MainActor
final class CoreDataMemoSyncStorage: MemoSyncStorage {
    private let coreDataManager: CoreDataManageable

    init(coreDataManager: CoreDataManageable) {
        self.coreDataManager = coreDataManager
    }

    func fetchPendingChanges() throws -> [MemoCloudRecordChange] {
        try fetchPendingChanges(matching: nil)
    }

    func fetchPendingChanges(ids: Set<UUID>) throws -> [MemoCloudRecordChange] {
        guard !ids.isEmpty else { return [] }
        return try fetchPendingChanges(matching: NSPredicate(format: "memoID IN %@", Array(ids)))
    }

    private func fetchPendingChanges(matching predicate: NSPredicate?) throws -> [MemoCloudRecordChange] {
        let request = PendingMemoSyncEntity.fetchRequest()
        request.predicate = predicate
        request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: true)]
        return try coreDataManager.fetch(request).compactMap { row in
            guard let id = row.memoID, let operation = row.operation.flatMap(MemoCloudPendingOperation.init(rawValue:)) else {
                return nil
            }
            return operation == .save ? .save(id) : .delete(id)
        }
    }

    func hasPendingChange(_ change: MemoCloudRecordChange) throws -> Bool {
        let request = PendingMemoSyncEntity.fetchRequest()
        request.predicate = NSPredicate(format: "memoID == %@ AND operation == %@", change.id as CVarArg, change.operation.rawValue)
        request.fetchLimit = 1
        return try !coreDataManager.fetch(request).isEmpty
    }

    func upsertPendingChanges(_ changes: [MemoCloudRecordChange]) throws {
        try MemoSyncOutbox(coreDataManager: coreDataManager).save(changes)
    }

    func removePendingChanges(ids: [UUID], matching operation: MemoCloudPendingOperation?) throws {
        guard !ids.isEmpty else { return }
        let request = PendingMemoSyncEntity.fetchRequest()
        let idPredicate = NSPredicate(format: "memoID IN %@", ids)
        if let operation {
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                idPredicate, NSPredicate(format: "operation == %@", operation.rawValue)
            ])
        } else {
            request.predicate = idPredicate
        }
        try deleteOutboxRows(matching: request)
    }

    func clearAllPendingChanges() throws {
        try deleteOutboxRows(matching: PendingMemoSyncEntity.fetchRequest())
    }

    private func deleteOutboxRows(matching request: NSFetchRequest<PendingMemoSyncEntity>) throws {
        let rows = try coreDataManager.fetch(request)
        guard !rows.isEmpty else { return }
        rows.forEach(coreDataManager.delete)
        do {
            try coreDataManager.saveContext()
        } catch {
            rows.forEach { coreDataManager.context.refresh($0, mergeChanges: false) }
            throw error
        }
    }

    func fetchAllPayloads() throws -> [SyncedMemoPayload] {
        let request = MemoEntity.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        return try coreDataManager.fetch(request).compactMap(makePayload(from:))
    }

    func fetchPayload(id: UUID) throws -> SyncedMemoPayload? {
        try fetchEntity(id: id).flatMap(makePayload(from:))
    }

    func upsertRemotePayload(_ payload: SyncedMemoPayload) throws {
        let context = coreDataManager.context
        let existing = try fetchEntity(id: payload.id)
        let entity = existing ?? MemoEntity(context: context)
        entity.id = payload.id
        entity.characterNameEN = payload.characterName
        entity.title = payload.title
        entity.body = payload.body
        entity.isPinned = payload.isPinned
        entity.updatedAt = payload.updatedAt
        entity.pinUpdatedAt = payload.pinUpdatedAt
        entity.cloudSystemFields = payload.cloudSystemFields

        do {
            try coreDataManager.saveContext()
        } catch {
            if existing == nil {
                context.delete(entity)
            } else {
                context.refresh(entity, mergeChanges: false)
            }
            throw error
        }
    }

    func deleteLocalMemo(id: UUID) throws -> Bool {
        guard let entity = try fetchEntity(id: id) else { return false }
        coreDataManager.delete(entity)
        do {
            try coreDataManager.saveContext()
        } catch {
            coreDataManager.context.refresh(entity, mergeChanges: false)
            throw error
        }
        return true
    }

    func applyRemoteDeletion(id: UUID) throws -> Bool {
        let memoRequest = MemoEntity.fetchRequest()
        memoRequest.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        let memos = try coreDataManager.fetch(memoRequest)

        let outboxRequest = PendingMemoSyncEntity.fetchRequest()
        outboxRequest.predicate = NSPredicate(format: "memoID == %@", id as CVarArg)
        let outboxRows = try coreDataManager.fetch(outboxRequest)

        let deletedObjects: [NSManagedObject] = memos + outboxRows
        guard !deletedObjects.isEmpty else { return false }
        deletedObjects.forEach(coreDataManager.delete)
        do {
            try coreDataManager.saveContext()
        } catch {
            deletedObjects.forEach { coreDataManager.context.refresh($0, mergeChanges: false) }
            throw error
        }
        return !memos.isEmpty
    }

    func updateCloudSystemFields(_ data: Data?, for id: UUID) throws {
        guard let entity = try fetchEntity(id: id) else { return }
        entity.cloudSystemFields = data
        do {
            try coreDataManager.saveContext()
        } catch {
            coreDataManager.context.refresh(entity, mergeChanges: false)
            throw error
        }
    }

    func clearAllCloudSystemFields() throws {
        let entities = try coreDataManager.fetch(MemoEntity.fetchRequest())
        guard !entities.isEmpty else { return }
        entities.forEach { $0.cloudSystemFields = nil }
        do {
            try coreDataManager.saveContext()
        } catch {
            entities.forEach { coreDataManager.context.refresh($0, mergeChanges: false) }
            throw error
        }
    }

    private func fetchEntity(id: UUID) throws -> MemoEntity? {
        let request = MemoEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try coreDataManager.fetch(request).first
    }

    private func makePayload(from entity: MemoEntity) -> SyncedMemoPayload? {
        guard let id = entity.id else { return nil }
        return SyncedMemoPayload(
            id: id,
            characterName: entity.characterNameEN ?? "common",
            title: entity.title ?? "",
            body: entity.body ?? "",
            isPinned: entity.isPinned,
            updatedAt: entity.updatedAt ?? Date(),
            pinUpdatedAt: entity.pinUpdatedAt,
            cloudSystemFields: entity.cloudSystemFields
        )
    }
}


// Stages outbox writes in the caller's context so the memo and its sync intent
// are committed together. Restore only the rows owned by this write on failure.
struct MemoSyncOutbox {
    let coreDataManager: CoreDataManageable

    func save(_ changes: [MemoCloudRecordChange]) throws {
        let context = coreDataManager.context
        var inserted: [PendingMemoSyncEntity] = []
        var updated: [PendingMemoSyncEntity] = []
        var changesByID: [UUID: MemoCloudRecordChange] = [:]
        for change in changes {
            changesByID[change.id] = change
        }

        do {
            for (id, change) in changesByID {
                let request = PendingMemoSyncEntity.fetchRequest()
                request.predicate = NSPredicate(format: "memoID == %@", id as CVarArg)
                request.fetchLimit = 1
                let row: PendingMemoSyncEntity
                if let existing = try coreDataManager.fetch(request).first {
                    row = existing
                    updated.append(row)
                } else {
                    row = PendingMemoSyncEntity(context: context)
                    row.memoID = id
                    inserted.append(row)
                }
                row.operation = change.operation.rawValue
                row.updatedAt = Date()
            }
            try coreDataManager.saveContext()
        } catch {
            inserted.forEach { context.delete($0) }
            updated.forEach { context.refresh($0, mergeChanges: false) }
            throw error
        }
    }
}

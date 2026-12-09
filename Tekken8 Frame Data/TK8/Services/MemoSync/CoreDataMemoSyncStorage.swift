import CoreData
import Foundation

@MainActor
protocol MemoSyncStorage {
    func fetchAllPayloads() throws -> [SyncedMemoPayload]
    func fetchPayload(id: UUID) throws -> SyncedMemoPayload?
    func upsertRemotePayload(_ payload: SyncedMemoPayload) throws
    func deleteLocalMemo(id: UUID) throws -> Bool
    func updateCloudSystemFields(_ data: Data?, for id: UUID) throws
    func clearAllCloudSystemFields() throws
}

@MainActor
final class CoreDataMemoSyncStorage: MemoSyncStorage {
    private let coreDataManager: CoreDataManageable

    init(coreDataManager: CoreDataManageable) {
        self.coreDataManager = coreDataManager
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

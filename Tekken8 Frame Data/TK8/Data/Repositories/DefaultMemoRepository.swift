//
//  MemoRepository.swift
//  TK8
//

import CoreData

protocol MemoRepository {
    // CRUD
    @discardableResult
    func save(character: String, title: String, body: String, isPinned: Bool) throws -> Memo
    func fetchMemos() throws -> [Memo]
    func update(memo: Memo) throws -> Memo?
    func delete(memo: Memo) throws
    func upsert(memos: [Memo]) throws -> MemoImportResult
    @discardableResult
    func restore(memos: [Memo], restoredAt: Date) throws -> [Memo]
}

extension MemoRepository {
    @discardableResult
    func restore(memos: [Memo]) throws -> [Memo] {
        try restore(memos: memos, restoredAt: Date())
    }
}

final class DefaultMemoRepository: MemoRepository {
    private let coreDataManager: CoreDataManageable
    private var outbox: MemoSyncOutbox { MemoSyncOutbox(coreDataManager: coreDataManager) }
    private let onLocalChange: ((MemoLocalChange) -> Void)?

    init(
        coreDataManager: CoreDataManageable,
        onLocalChange: ((MemoLocalChange) -> Void)? = nil
    ) {
        self.coreDataManager = coreDataManager
        self.onLocalChange = onLocalChange
    }

    @discardableResult
    func save(character: String, title: String, body: String, isPinned: Bool) throws -> Memo {
        let context = coreDataManager.context
        let entity = MemoEntity(context: context)
        let now = Date()
        let id = UUID()
        entity.id = id
        entity.characterNameEN = character
        entity.title = title
        entity.body = body
        entity.isPinned = isPinned
        entity.updatedAt = now
        entity.pinUpdatedAt = now
        do {
            try outbox.save([.save(id)])
        } catch {
            context.delete(entity)
            throw error
        }
        let saved = makeMemo(from: entity)
        onLocalChange?(.saved(saved.id))
        return saved
    }

    func upsert(memos: [Memo]) throws -> MemoImportResult {
        var insertedCount = 0
        var updatedCount = 0
        var skippedCount = 0
        var changedIDs: [UUID] = []

        let context = coreDataManager.context
        var insertedEntities = Set<MemoEntity>()
        var updatedEntities = Set<MemoEntity>()

        do {
            for memo in memos {
                if let entity = try fetchMemoEntity(id: memo.id) {
                    guard shouldUpdate(entity: entity, with: memo) else {
                        skippedCount += 1
                        continue
                    }
                    if !insertedEntities.contains(entity) {
                        updatedEntities.insert(entity)
                    }
                    apply(memo, to: entity, timestamp: memo.updatedAt)
                    changedIDs.append(memo.id)
                    updatedCount += 1
                } else {
                    let entity = MemoEntity(context: context)
                    apply(memo, to: entity, timestamp: memo.updatedAt)
                    insertedEntities.insert(entity)
                    changedIDs.append(memo.id)
                    insertedCount += 1
                }
            }
            try outbox.save(changedIDs.map(MemoCloudRecordChange.save))
        } catch {
            insertedEntities.forEach { context.delete($0) }
            updatedEntities.forEach { context.refresh($0, mergeChanges: false) }
            throw error
        }
        for id in changedIDs {
            onLocalChange?(.updated(id))
        }
        return MemoImportResult(
            insertedCount: insertedCount,
            updatedCount: updatedCount,
            skippedCount: skippedCount
        )
    }

    @discardableResult
    func restore(memos: [Memo], restoredAt: Date) throws -> [Memo] {
        guard !memos.isEmpty else { return [] }
        let context = coreDataManager.context
        var insertedEntities = Set<MemoEntity>()
        var updatedEntities = Set<MemoEntity>()
        var restoredEntities: [MemoEntity] = []

        do {
            for memo in memos {
                let existing = try fetchMemoEntity(id: memo.id)
                let entity = existing ?? MemoEntity(context: context)
                if existing == nil {
                    insertedEntities.insert(entity)
                } else if !insertedEntities.contains(entity) {
                    updatedEntities.insert(entity)
                }

                // Advance both revisions even when the device clock moved backwards.
                let latest = max(memo.updatedAt, entity.updatedAt ?? .distantPast, entity.pinUpdatedAt ?? .distantPast)
                let revision = restoredAt > latest ? restoredAt : latest.addingTimeInterval(0.001)
                apply(memo, to: entity, timestamp: revision)
                restoredEntities.append(entity)
            }
            try outbox.save(restoredEntities.compactMap(\.id).map(MemoCloudRecordChange.save))
        } catch {
            insertedEntities.forEach { context.delete($0) }
            updatedEntities.forEach { context.refresh($0, mergeChanges: false) }
            throw error
        }

        let restoredMemos = restoredEntities.map(makeMemo(from:))
        for memo in restoredMemos {
            onLocalChange?(.updated(memo.id))
        }
        return restoredMemos
    }
    
    func fetchMemos() throws -> [Memo] {
        let request = MemoEntity.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        let result = try coreDataManager.fetch(request)
        return result.map(makeMemo(from:))
    }

    private func makeMemo(from entity: MemoEntity) -> Memo {
        Memo(
            id: entity.id ?? UUID(),
            characterName: entity.characterNameEN ?? "none",
            title: entity.title ?? "",
            body: entity.body ?? "",
            isPinned: entity.isPinned,
            updatedAt: entity.updatedAt ?? Date()
        )
    }

    func update(memo: Memo) throws -> Memo? {
        guard let entity = try fetchMemoEntity(id: memo.id) else { return nil }

        // Pin만 바뀐경우 Date를 갱신하면 안됨 (단, 동기화용 pinUpdatedAt은 별도로 갱신한다)
        if isPinOnlyChanged(from: entity, to: memo) {
            entity.isPinned = memo.isPinned
            entity.pinUpdatedAt = Date()
        } else {
            let now = Date()
            let previousUpdatedAt = entity.updatedAt
            let didChangePin = entity.isPinned != memo.isPinned
            entity.characterNameEN = memo.characterName
            entity.title = memo.title
            entity.body = memo.body
            entity.isPinned = memo.isPinned
            entity.updatedAt = now
            if didChangePin {
                entity.pinUpdatedAt = now
            } else if entity.pinUpdatedAt == nil {
                entity.pinUpdatedAt = previousUpdatedAt ?? now
            }
        }
        do {
            try outbox.save([.save(memo.id)])
        } catch {
            coreDataManager.context.refresh(entity, mergeChanges: false)
            throw error
        }
        let saved = makeMemo(from: entity)
        onLocalChange?(.updated(saved.id))
        return saved
    }
    
    func delete(memo: Memo) throws {
        let request = MemoEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", memo.id as CVarArg)
        guard let willDeleteMemo = try coreDataManager.fetch(request).first else { return }
        coreDataManager.delete(willDeleteMemo)
        do {
            try outbox.save([.delete(memo.id)])
        } catch {
            coreDataManager.context.refresh(willDeleteMemo, mergeChanges: false)
            throw error
        }
        onLocalChange?(.deleted(memo.id))
    }

    private func isPinOnlyChanged(from entity: MemoEntity, to memo: Memo) -> Bool {
        return entity.characterNameEN == memo.characterName &&
            memo.hasSameContent(title: entity.title, body: entity.body) &&
            entity.isPinned != memo.isPinned
    }

    private func fetchMemoEntity(id: UUID) throws -> MemoEntity? {
        let request = MemoEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try coreDataManager.fetch(request).first
    }

    private func shouldUpdate(entity: MemoEntity, with memo: Memo) -> Bool {
        let updatedAt = entity.updatedAt ?? .distantPast
        return memo.updatedAt > updatedAt
    }

    private func apply(_ memo: Memo, to entity: MemoEntity, timestamp: Date) {
        entity.id = memo.id
        entity.characterNameEN = memo.characterName
        entity.title = memo.title
        entity.body = memo.body
        entity.isPinned = memo.isPinned
        entity.updatedAt = timestamp
        entity.pinUpdatedAt = timestamp
    }
}

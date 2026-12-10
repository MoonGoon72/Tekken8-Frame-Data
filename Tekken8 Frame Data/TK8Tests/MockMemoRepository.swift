//
//  MockMemoRepository.swift
//  TK8Tests
//

@testable import TK8
import Foundation

final class MockMemoRepository: MemoRepository {
    var memos: [Memo] = []
    var saveError: Error?
    var updateError: Error?
    private(set) var updateCallCount = 0
    var updateTimestamp: Date?
    var deleteError: Error?
    var fetchError: Error?

    func save(character: String, title: String, body: String, isPinned: Bool) throws -> Memo {
        if let error = saveError { throw error }
        let memo = Memo(id: UUID(), characterName: character, title: title, body: body, isPinned: isPinned, updatedAt: Date())
        memos.append(memo)
        return memo
    }

    func fetchMemos() throws -> [Memo] {
        if let error = fetchError { throw error }
        return memos
    }

    func update(memo: Memo) throws -> Memo? {
        updateCallCount += 1
        if let error = updateError { throw error }
        guard let index = memos.firstIndex(where: { $0.id == memo.id }) else { return nil }
        var savedMemo = memo
        savedMemo.updatedAt = updateTimestamp ?? memo.updatedAt
        memos[index] = savedMemo
        return savedMemo
    }

    func delete(memo: Memo) throws {
        if let error = deleteError { throw error }
        memos.removeAll { $0.id == memo.id }
    }

    func upsert(memos: [Memo]) throws -> MemoImportResult {
        var insertedCount = 0
        var updatedCount = 0
        var skippedCount = 0

        for memo in memos {
            guard let index = self.memos.firstIndex(where: { $0.id == memo.id }) else {
                self.memos.append(memo)
                insertedCount += 1
                continue
            }
            guard memo.updatedAt > self.memos[index].updatedAt else {
                skippedCount += 1
                continue
            }
            self.memos[index] = memo
            updatedCount += 1
        }

        return MemoImportResult(
            insertedCount: insertedCount,
            updatedCount: updatedCount,
            skippedCount: skippedCount
        )
    }

    func restore(memos: [Memo], restoredAt: Date) throws -> [Memo] {
        if let error = saveError { throw error }
        var restored: [Memo] = []
        for var memo in memos {
            memo.updatedAt = restoredAt
            if let index = self.memos.firstIndex(where: { $0.id == memo.id }) {
                self.memos[index] = memo
            } else {
                self.memos.append(memo)
            }
            restored.append(memo)
        }
        return restored
    }
}

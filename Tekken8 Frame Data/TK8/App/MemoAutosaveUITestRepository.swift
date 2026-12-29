#if DEBUG && targetEnvironment(simulator)
import Foundation

final class MemoAutosaveUITestRepository: MemoRepository {
    // Each launch starts empty and rejects its first write, then allows retry.
    private var memos: [Memo] = []
    private var shouldFail = true

    func save(character: String, title: String, body: String, isPinned: Bool) throws -> Memo {
        if shouldFail {
            shouldFail = false
            throw CocoaError(.fileWriteOutOfSpace)
        }

        let memo = Memo(id: UUID(), characterName: character, title: title, body: body, isPinned: isPinned, updatedAt: Date())
        memos.insert(memo, at: 0)
        return memo
    }

    func fetchMemos() throws -> [Memo] { memos }

    func update(memo: Memo) throws -> Memo? {
        guard let index = memos.firstIndex(where: { $0.id == memo.id }) else { return nil }
        memos[index] = memo
        return memo
    }

    func delete(memo: Memo) throws {
        memos.removeAll { $0.id == memo.id }
    }

    func upsert(memos: [Memo]) throws -> MemoImportResult {
        throw CocoaError(.featureUnsupported)
    }

    func restore(memos: [Memo], restoredAt: Date) throws -> [Memo] {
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
#endif

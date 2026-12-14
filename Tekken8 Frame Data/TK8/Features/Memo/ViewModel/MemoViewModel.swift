//
//  MemoViewModel.swift
//  TK8
//

import Combine
import Foundation

final class MemoViewModel: ObservableObject {
    @Published private(set) var filteredMemos: [Memo] = []
    private(set) var memos: [Memo] = []
    private let remoteRefreshSubject = PassthroughSubject<[Memo], Never>()
    var remoteRefreshPublisher: AnyPublisher<[Memo], Never> { remoteRefreshSubject.eraseToAnyPublisher() }
    private let memoRepository: MemoRepository
    private let memoBackupCodec: MemoBackupCodec
    private var searchKeyword = ""
    private var syncSubscription: AnyCancellable?

    init(
        memoRepository: MemoRepository,
        memoBackupCodec: MemoBackupCodec = MemoBackupCodec(),
        remoteChangesPublisher: AnyPublisher<Void, Never>? = nil
    ) {
        self.memoRepository = memoRepository
        self.memoBackupCodec = memoBackupCodec
        self.syncSubscription = remoteChangesPublisher?
            .sink { [weak self] in
                guard let self else { return }
                if (try? self.fetch()) != nil {
                    self.remoteRefreshSubject.send(self.memos)
                }
            }
    }

    // MARK: CRUD methods

    func fetch() throws {
        memos = try memoRepository.fetchMemos()
        applyFilter()
    }

    func latestMemo(id: UUID) throws -> Memo? {
        try memoRepository.fetchMemos().first { $0.id == id }
    }

    func create(character: String, title: String, body: String, isPinned: Bool, onPersisted: (Memo) -> Void = { _ in }) throws {
        let savedMemo = try memoRepository.save(character: character, title: title, body: body, isPinned: isPinned)
        onPersisted(savedMemo)
        do {
            try fetch()
        } catch {
            applySavedMemo(savedMemo)
            throw error
        }
    }

    @discardableResult
    func update(memo: Memo, onPersisted: (Memo) -> Void = { _ in }) throws -> Memo? {
        guard let savedMemo = try memoRepository.update(memo: memo) else { return nil }
        onPersisted(savedMemo)

        applySavedMemo(savedMemo)
        return savedMemo
    }

    /// Acknowledges each completed write. Later deletions or the list refresh can still fail.
    func delete(memos: [Memo], onDeleted: (Memo) -> Void = { _ in }) throws {
        var deletedIDs = Set<UUID>()
        do {
            for memo in memos {
                try memoRepository.delete(memo: memo)
                deletedIDs.insert(memo.id)
                onDeleted(memo)
            }
            try fetch()
        } catch {
            if !deletedIDs.isEmpty {
                self.memos.removeAll { deletedIDs.contains($0.id) }
                filteredMemos.removeAll { deletedIDs.contains($0.id) }
            }
            throw error
        }
    }

    func exportMemos() throws -> MemoBackupExport {
        let exportedAt = Date()
        let memos = try memoRepository.fetchMemos()
        let data = try memoBackupCodec.encode(memos: memos, exportedAt: exportedAt)
        return MemoBackupExport(
            data: data,
            fileName: MemoBackupDocument.fileName(exportedAt: exportedAt)
        )
    }

    func importMemos(from data: Data) throws -> MemoImportResult {
        let memos = try memoBackupCodec.decodeMemos(from: data)
        let result = try memoRepository.upsert(memos: memos)
        try fetch()
        return result
    }

    // MARK: Filter method

    func filter(by keyword: String) {
        searchKeyword = keyword
        applyFilter()
    }

    func resetFilter() {
        filter(by: "")
    }

    // MARK: Private methods

    private func applyFilter() {
        if searchKeyword.isEmpty {
            filteredMemos = memos
        } else {
            filteredMemos = memos.filter {
                $0.title.contains(searchKeyword) || $0.body.contains(searchKeyword)
            }
        }
    }

    private func applySavedMemo(_ savedMemo: Memo) {
        if let index = memos.firstIndex(where: { $0.id == savedMemo.id }) {
            memos[index] = savedMemo
        } else {
            memos.append(savedMemo)
        }
        memos.sort { $0.updatedAt > $1.updatedAt }
        applyFilter()
    }
}

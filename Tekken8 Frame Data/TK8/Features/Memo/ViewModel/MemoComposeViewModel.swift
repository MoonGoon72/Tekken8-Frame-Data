import Combine
import Foundation

@MainActor
final class MemoComposeViewModel {
    enum SaveResult: Equatable {
        case empty
        case emptyAfterMerge
        case skipped
        case persisted
        case failed
        case deletedRemotely
    }

    enum RemoteSyncUpdate: Equatable {
        case ignored
        case updatedReadingView
        case deletedWhileReading
    }

    private let memoViewModel: MemoViewModel
    private let analytics: AnalyticsClient
    private let draftStore: MemoDraftStore
    private var draftID: UUID
    private var editBaseline: Memo?
    private var latestRemoteMemo: Memo?
    private var wasDeletedRemotelyWhileEditing = false
    let restoredDraft: MemoDraft?
    private(set) var memo: Memo?
    private(set) var isEditing: Bool
    var characterName: String
    private(set) var isPinned: Bool
    var remoteRefreshPublisher: AnyPublisher<Void, Never> { memoViewModel.remoteRefreshPublisher }

    init(
        memoViewModel: MemoViewModel,
        memo: Memo?,
        analytics: AnalyticsClient,
        draft: MemoDraft? = nil,
        draftStore: MemoDraftStore? = nil
    ) {
        self.memoViewModel = memoViewModel
        self.analytics = analytics
        self.draftStore = draftStore ?? MemoDraftStore()
        draftID = draft?.id ?? memo?.id ?? UUID()
        restoredDraft = draft
        self.memo = memo
        editBaseline = draft?.memo ?? memo
        if let draftMemo = draft?.memo, let memo, memo != draftMemo {
            latestRemoteMemo = memo
        }
        isEditing = memo == nil || draft != nil
        characterName = draft?.characterName ?? memo?.characterName ?? "common"
        isPinned = draft?.isPinned ?? memo?.isPinned ?? false
    }

    func beginEditing() {
        editBaseline = memo
        latestRemoteMemo = nil
        wasDeletedRemotelyWhileEditing = false
        isEditing = true
        analytics.log(.memoComposeStarted(mode: memo == nil ? .create : .edit))
    }

    func finishEditing(title: String, body: String) -> SaveResult {
        let result = persist(title: title, body: body, isLeavingEditor: false)
        if result == .persisted || result == .skipped || result == .deletedRemotely {
            isEditing = false
        }
        return result
    }

    func autosave(title: String, body: String) -> UUID? {
        let result = persist(title: title, body: body, isLeavingEditor: true)
        guard result == .failed || result == .emptyAfterMerge else { return nil }
        draftStore.retain(MemoDraft(
            id: draftID,
            memo: editBaseline ?? memo,
            title: title,
            rawBody: body,
            characterName: characterName,
            isPinned: isPinned
        ))
        return draftID
    }

    func refreshFromStorage() -> RemoteSyncUpdate {
        guard let id = memo?.id else { return .ignored }
        do {
            let latest = try memoViewModel.latestMemo(id: id)
            return applyRemoteRefresh(latest)
        } catch {
            return .ignored
        }
    }

    @discardableResult
    func applyRemoteRefresh(_ latest: Memo?) -> RemoteSyncUpdate {
        guard let current = memo else { return .ignored }
        if isEditing {
            latestRemoteMemo = latest
            wasDeletedRemotelyWhileEditing = latest == nil
            return .ignored
        }

        if let latest {
            guard latest != current else { return .ignored }
            memo = latest
            characterName = latest.characterName
            isPinned = latest.isPinned
            return .updatedReadingView
        }
        return .deletedWhileReading
    }

    func togglePin(title: String, body: String) -> Bool {
        isPinned.toggle()
        if !isEditing {
            let result = persist(title: title, body: body, isLeavingEditor: false)
            if result == .failed || result == .emptyAfterMerge {
                isPinned.toggle()
                return false
            }
        }
        return true
    }

    private func persist(title: String, body: String, isLeavingEditor: Bool) -> SaveResult {
        let mode: TK8AnalyticsMemoMode = memo == nil ? .create : .edit
        // Reuse the original stored string when only metadata changes.
        let storedBody: String
        let baseline = isEditing ? editBaseline : memo
        if let baseline, baseline.title.utf8.elementsEqual(title.utf8), baseline.rawBody.utf8.elementsEqual(body.utf8) {
            storedBody = baseline.body
        } else {
            storedBody = title + "\n" + body
        }
        var effectiveLatest = latestRemoteMemo
        var effectiveDeletedRemotely = wasDeletedRemotelyWhileEditing
        if let currentID = memo?.id {
            do {
                if let stored = try memoViewModel.latestMemo(id: currentID) {
                    effectiveLatest = stored != baseline ? stored : nil
                    effectiveDeletedRemotely = false
                } else {
                    effectiveLatest = nil
                    effectiveDeletedRemotely = true
                }
            } catch {
                // Keep last observed remote refresh state when repository lookup fails.
            }
        }
        switch memoSaveDecision(
            memo: baseline,
            selectedCharacterName: characterName,
            title: title,
            body: storedBody,
            isPinned: isPinned
        ) {
        case .emptyContent:
            if isLeavingEditor {
                analytics.log(.memoSaveSkipped(mode: mode, reason: .emptyContent))
            }
            return .empty
        case .unchanged:
            clearRestoredDraft()
            analytics.log(.memoSaveSkipped(mode: mode, reason: .noChanges))
            if effectiveDeletedRemotely {
                wasDeletedRemotelyWhileEditing = false
                return .deletedRemotely
            }
            if let effectiveLatest {
                adopt(effectiveLatest)
            }
            return .skipped
        case .create, .update:
            var didPersist = false
            func recordPersistence(_ persistedMemo: Memo) {
                if isEditing {
                    draftStore.remove(id: draftID)
                }
                wasDeletedRemotelyWhileEditing = false
                adopt(persistedMemo)
                draftID = persistedMemo.id
                didPersist = true
                analytics.log(.memoSaveSucceeded(mode: mode))
            }

            do {
                if var updated = memo {
                    updated.characterName = characterName
                    updated.title = title
                    updated.body = storedBody
                    updated.isPinned = isPinned
                    if let baseline, let latest = effectiveLatest {
                        updated = latest
                        if characterName != baseline.characterName { updated.characterName = characterName }
                        if isPinned != baseline.isPinned { updated.isPinned = isPinned }
                        let changedTitle = !baseline.title.utf8.elementsEqual(title.utf8)
                        let changedBody = !baseline.rawBody.utf8.elementsEqual(body.utf8)
                        if changedTitle { updated.title = title }
                        if changedTitle || changedBody {
                            updated.body = updated.title + "\n" + (changedBody ? body : latest.rawBody)
                            if updated.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               updated.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                return .emptyAfterMerge
                            }
                        }
                        if updated.characterName == latest.characterName, updated.isPinned == latest.isPinned,
                           latest.hasSameContent(title: updated.title, body: updated.body) {
                            clearRestoredDraft()
                            adopt(latest)
                            analytics.log(.memoSaveSkipped(mode: mode, reason: .noChanges))
                            return .skipped
                        }
                    }
                    let saved = try memoViewModel.update(memo: updated, onPersisted: recordPersistence)
                    if saved == nil, effectiveDeletedRemotely {
                        try memoViewModel.create(
                            character: characterName,
                            title: title,
                            body: storedBody,
                            isPinned: isPinned,
                            onPersisted: recordPersistence
                        )
                    }
                } else {
                    try memoViewModel.create(
                        character: characterName,
                        title: title,
                        body: storedBody,
                        isPinned: isPinned,
                        onPersisted: recordPersistence
                    )
                }
            } catch {
                // The list uses the saved memo if a post-create refresh fails.
            }
            guard didPersist else {
                analytics.log(.memoSaveFailed(mode: mode, failureCode: .repositoryError))
                return .failed
            }
            return .persisted
        }
    }

    func delete() throws {
        guard let memo else {
            clearRestoredDraft()
            return
        }

        var didDelete = false
        do {
            try memoViewModel.delete(memos: [memo]) { deletedMemo in
                draftStore.remove(id: deletedMemo.id)
                didDelete = true
            }
        } catch where didDelete {
            // The write completed before the list refresh failed.
        }
    }

    private func adopt(_ memo: Memo) {
        self.memo = memo
        editBaseline = memo
        latestRemoteMemo = nil
        characterName = memo.characterName
        isPinned = memo.isPinned
    }

    private func clearRestoredDraft() {
        if let restoredDraft {
            draftStore.remove(id: restoredDraft.id)
        }
    }
}

enum MemoSaveDecision: Equatable {
    case emptyContent
    case create
    case unchanged
    case update
}

func memoSaveDecision(
    memo: Memo?,
    selectedCharacterName: String?,
    title: String,
    body: String,
    isPinned: Bool
) -> MemoSaveDecision {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
    let preservesStoredContent = memo.map { $0.hasSameContent(title: title, body: body) } ?? false
    guard preservesStoredContent || !trimmedTitle.isEmpty || !trimmedBody.isEmpty else {
        return .emptyContent
    }
    guard let memo else { return .create }

    let selectedCharacter = selectedCharacterName ?? "common"
    guard memo.characterName != selectedCharacter ||
            !preservesStoredContent ||
            memo.isPinned != isPinned else {
        return .unchanged
    }
    return .update
}

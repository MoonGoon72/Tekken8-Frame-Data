import Combine
import Foundation

@MainActor
final class MemoRecoverySnapshotListViewModel {
    @Published private(set) var snapshots: [MemoRecoverySnapshotSummary] = []
    @Published private(set) var loadFailed = false

    private let snapshotStore: any MemoRecoverySnapshotStoring
    private let analytics: AnalyticsClient

    init(
        snapshotStore: any MemoRecoverySnapshotStoring,
        analytics: AnalyticsClient
    ) {
        self.snapshotStore = snapshotStore
        self.analytics = analytics
    }

    func reload() {
        do {
            snapshots = try snapshotStore.listSnapshots()
            loadFailed = false
        } catch {
            snapshots = []
            loadFailed = true
        }
    }

    func logScreenViewed() {
        analytics.log(.screenViewed(.memoRecoverySnapshots))
    }

    func formattedDate(for snapshot: MemoRecoverySnapshotSummary) -> String {
        DateFormatter.localizedString(from: snapshot.createdAt, dateStyle: .medium, timeStyle: .short)
    }

    func subtitle(for snapshot: MemoRecoverySnapshotSummary) -> String {
        "\(snapshot.reason.localizedTitle) · \(Self.memoCountText(for: snapshot.memoCount))"
    }

    static func memoCountText(for count: Int) -> String {
        if count == 1 {
            return "1 memo".localized()
        }
        return String(format: "%d memos".localized(), count)
    }
}

enum MemoRecoveryRestoreResult: Equatable {
    case restored(count: Int)
    case failed
}

@MainActor
final class MemoRecoverySnapshotDetailViewModel {
    let snapshot: MemoRecoverySnapshotSummary

    @Published private(set) var memos: [Memo] = []
    @Published private(set) var loadFailed = false
    @Published private(set) var isRestoring = false

    private let snapshotStore: any MemoRecoverySnapshotStoring
    private let memoRepository: MemoRepository
    private let syncService: (any MemoCloudSyncing)?
    private let analytics: AnalyticsClient
    private let now: () -> Date

    init(
        snapshot: MemoRecoverySnapshotSummary,
        snapshotStore: any MemoRecoverySnapshotStoring,
        memoRepository: MemoRepository,
        syncService: (any MemoCloudSyncing)?,
        analytics: AnalyticsClient,
        now: @escaping () -> Date = Date.init
    ) {
        self.snapshot = snapshot
        self.snapshotStore = snapshotStore
        self.memoRepository = memoRepository
        self.syncService = syncService
        self.analytics = analytics
        self.now = now
    }

    var formattedCreatedAt: String {
        DateFormatter.localizedString(from: snapshot.createdAt, dateStyle: .medium, timeStyle: .short)
    }

    var summaryDetailText: String {
        let header = "\(snapshot.reason.localizedTitle) · \(MemoRecoverySnapshotListViewModel.memoCountText(for: snapshot.memoCount))"
        return "\(header)\n\("Memos created after this recovery point are kept.".localized())"
    }

    var canRestoreAll: Bool {
        !memos.isEmpty && !isRestoring && !loadFailed
    }

    func loadMemos() {
        do {
            let loaded = try snapshotStore.loadMemos(for: snapshot.id)
            memos = loaded.sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned {
                    return lhs.isPinned && !rhs.isPinned
                }
                return lhs.updatedAt > rhs.updatedAt
            }
            loadFailed = false
        } catch {
            memos = []
            loadFailed = true
        }
    }

    func restoreSingle(_ memo: Memo) async -> MemoRecoveryRestoreResult {
        await restore(memos: [memo], scope: .single)
    }

    func restoreAll() async -> MemoRecoveryRestoreResult {
        await restore(memos: memos, scope: .all)
    }

    private func restore(
        memos targetMemos: [Memo],
        scope: TK8AnalyticsMemoSnapshotRestoreScope
    ) async -> MemoRecoveryRestoreResult {
        guard !targetMemos.isEmpty, !isRestoring else { return .failed }
        isRestoring = true
        defer { isRestoring = false }

        do {
            let currentMemos = try memoRepository.fetchMemos()
            let timestamp = now()
            if !currentMemos.isEmpty {
                let saved = try snapshotStore.saveSnapshot(
                    memos: currentMemos,
                    reason: .beforeRestore,
                    createdAt: timestamp
                )
                guard saved != nil else { return .failed }
            }
            let restored = try memoRepository.restore(memos: targetMemos, restoredAt: timestamp)
            analytics.log(.memoSnapshotRestored(scope: scope))
            await syncService?.notifyMemosRestored(restored.map(\.id))
            return .restored(count: restored.count)
        } catch {
            return .failed
        }
    }

    static func displayCharacterName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("common") == .orderedSame || trimmed.caseInsensitiveCompare("none") == .orderedSame {
            return "General".localized()
        }
        return trimmed
    }

    static func displayTitle(for memo: Memo) -> String {
        let trimmed = memo.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Memo".localized() : trimmed
    }

    static func formattedModifiedDate(for memo: Memo) -> String {
        DateFormatter.localizedString(from: memo.updatedAt, dateStyle: .short, timeStyle: .short)
    }

    static func bodyPreview(for memo: Memo, maxLength: Int = 120) -> String {
        let trimmed = memo.rawBody
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let singleLine = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard singleLine.count > maxLength else { return singleLine }
        let endIndex = singleLine.index(singleLine.startIndex, offsetBy: maxLength)
        return String(singleLine[..<endIndex]) + "…"
    }
}

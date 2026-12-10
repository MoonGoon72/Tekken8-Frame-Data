import Foundation

enum MemoRecoverySnapshotReason: String, Codable, Equatable, Sendable {
    case beforeInitialSync = "before_initial_sync"
    case beforeRemoteChange = "before_remote_change"
    case beforeRestore = "before_restore"

    var localizedTitle: String {
        switch self {
        case .beforeInitialSync:
            return "Before first sync".localized()
        case .beforeRemoteChange:
            return "Before iCloud sync update".localized()
        case .beforeRestore:
            return "Before snapshot restore".localized()
        }
    }
}

struct MemoRecoverySnapshotSummary: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let createdAt: Date
    let reason: MemoRecoverySnapshotReason
    let memoCount: Int
    let fileName: String
}

protocol MemoRecoverySnapshotStoring: AnyObject {
    var enforcesSnapshotBeforeMutation: Bool { get }
    @discardableResult
    func saveSnapshot(memos: [Memo], reason: MemoRecoverySnapshotReason, createdAt: Date?) throws -> MemoRecoverySnapshotSummary?
    func listSnapshots() throws -> [MemoRecoverySnapshotSummary]
    func loadMemos(for snapshotID: UUID) throws -> [Memo]
    func prune(now: Date) throws
}

extension MemoRecoverySnapshotStoring {
    var enforcesSnapshotBeforeMutation: Bool { true }

    @discardableResult
    func saveSnapshot(memos: [Memo], reason: MemoRecoverySnapshotReason) throws -> MemoRecoverySnapshotSummary? {
        try saveSnapshot(memos: memos, reason: reason, createdAt: nil)
    }

    func prune() throws {
        try prune(now: Date())
    }
}

final class NoOpMemoRecoverySnapshotStore: MemoRecoverySnapshotStoring {
    let enforcesSnapshotBeforeMutation = false

    @discardableResult
    func saveSnapshot(memos: [Memo], reason: MemoRecoverySnapshotReason, createdAt: Date?) throws -> MemoRecoverySnapshotSummary? {
        nil
    }

    func listSnapshots() throws -> [MemoRecoverySnapshotSummary] {
        []
    }

    func loadMemos(for snapshotID: UUID) throws -> [Memo] {
        []
    }

    func prune(now: Date) throws {}
}

final class FileMemoRecoverySnapshotStore: MemoRecoverySnapshotStoring {
    static let maxSnapshotCount = 20
    static let retentionDays = 30
    private static let indexFileName = "index.json"

    let directoryURL: URL
    private let fileManager: FileManager
    private let codec: MemoBackupCodec
    private let now: () -> Date
    private let setDirectoryResourceValues: (inout URL, URLResourceValues) throws -> Void

    init(
        directoryURL: URL? = nil,
        fileManager: FileManager = .default,
        codec: MemoBackupCodec = MemoBackupCodec(),
        now: @escaping () -> Date = Date.init,
        setDirectoryResourceValues: @escaping (inout URL, URLResourceValues) throws -> Void = {
            try $0.setResourceValues($1)
        }
    ) {
        self.fileManager = fileManager
        self.codec = codec
        self.now = now
        self.setDirectoryResourceValues = setDirectoryResourceValues
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directoryURL = base.appendingPathComponent("MemoSyncSnapshots", isDirectory: true)
        }
    }

    @discardableResult
    func saveSnapshot(
        memos: [Memo],
        reason: MemoRecoverySnapshotReason,
        createdAt: Date?
    ) throws -> MemoRecoverySnapshotSummary? {
        guard !memos.isEmpty else { return nil }
        var entries = try loadRawIndex()
        try ensureDirectoryExists()

        let effectiveCreatedAt = createdAt ?? now()
        let id = UUID()
        let fileName = "\(id.uuidString).\(MemoBackupDocument.fileExtension)"
        let fileURL = directoryURL.appendingPathComponent(fileName)
        let data = try codec.encode(memos: memos, exportedAt: effectiveCreatedAt)
        try data.write(to: fileURL, options: .atomic)

        let summary = MemoRecoverySnapshotSummary(
            id: id,
            createdAt: effectiveCreatedAt,
            reason: reason,
            memoCount: memos.count,
            fileName: fileName
        )
        entries.append(summary)

        let referenceDate = max(now(), effectiveCreatedAt)
        let retained = try applyRetention(to: entries, now: referenceDate)
        return retained.first { $0.id == id }
    }

    func listSnapshots() throws -> [MemoRecoverySnapshotSummary] {
        guard fileManager.fileExists(atPath: indexURL.path) else { return [] }
        let entries = try loadRawIndex()
        return try applyRetention(to: entries, now: now())
    }

    func loadMemos(for snapshotID: UUID) throws -> [Memo] {
        let entries = try loadRawIndex()
        guard let summary = entries.first(where: { $0.id == snapshotID }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let fileURL = directoryURL.appendingPathComponent(summary.fileName)
        let data = try Data(contentsOf: fileURL)
        return try codec.decodeMemos(from: data)
    }

    func prune(now: Date) throws {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return }
        let entries = try loadRawIndex()
        _ = try applyRetention(to: entries, now: now)
    }

    // MARK: - Private helpers

    private var indexURL: URL {
        directoryURL.appendingPathComponent(Self.indexFileName)
    }

    private func ensureDirectoryExists() throws {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = directoryURL
        try setDirectoryResourceValues(&mutableURL, resourceValues)
    }

    private func loadRawIndex() throws -> [MemoRecoverySnapshotSummary] {
        guard fileManager.fileExists(atPath: indexURL.path) else { return [] }
        let data = try Data(contentsOf: indexURL)
        return try makeIndexDecoder().decode([MemoRecoverySnapshotSummary].self, from: data)
    }

    private func applyRetention(
        to entries: [MemoRecoverySnapshotSummary],
        now: Date
    ) throws -> [MemoRecoverySnapshotSummary] {
        let cutoff = now.addingTimeInterval(-TimeInterval(Self.retentionDays) * 86_400)
        let valid = entries
            .filter { entry in
                entry.createdAt >= cutoff &&
                fileManager.fileExists(atPath: directoryURL.appendingPathComponent(entry.fileName).path)
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }

        let retained = Array(valid.prefix(Self.maxSnapshotCount))
        let retainedFileNames = Set(retained.map(\.fileName))

        let indexData = try makeIndexEncoder().encode(retained)
        try indexData.write(to: indexURL, options: .atomic)

        if let files = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == MemoBackupDocument.fileExtension {
                if !retainedFileNames.contains(file.lastPathComponent) {
                    try? fileManager.removeItem(at: file)
                }
            }
        }

        return retained
    }

    private func makeIndexEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private func makeIndexDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

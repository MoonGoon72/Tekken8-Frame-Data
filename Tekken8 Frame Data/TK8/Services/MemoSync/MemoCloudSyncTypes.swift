import Foundation

enum MemoCloudSyncContainerConfig {
    static let containerIdentifier = "iCloud.com.moongoon.TK8"
    static let zoneName = "MemoZone"
    static let recordType = "Memo"
}

struct SyncedMemoPayload: Equatable, Sendable {
    let id: UUID
    var characterName: String
    var title: String
    var body: String
    var isPinned: Bool
    var updatedAt: Date
    var pinUpdatedAt: Date?
    var cloudSystemFields: Data?

    var memo: Memo {
        Memo(
            id: id,
            characterName: characterName,
            title: title,
            body: body,
            isPinned: isPinned,
            updatedAt: updatedAt
        )
    }

    func hasSameRevision(as other: Self) -> Bool {
        id == other.id
            && updatedAt == other.updatedAt
            && pinUpdatedAt == other.pinUpdatedAt
            && isPinned == other.isPinned
            && characterName.utf8.elementsEqual(other.characterName.utf8)
            && memo.hasSameContent(title: other.title, body: other.body)
    }
}

enum MemoLocalChange: Equatable, Sendable {
    case saved(UUID)
    case updated(UUID)
    case deleted(UUID)
}

enum MemoCloudAccountStatus: Equatable, Sendable {
    case available
    case noAccount
    case restricted
    case temporarilyUnavailable
    case couldNotDetermine
}

enum MemoCloudAccountChangeReason: Equatable, Sendable {
    case signIn
    case signOut
    case switchAccounts
}

enum MemoCloudSyncFailureCode: String, Equatable, Sendable {
    case noAccount = "no_account"
    case quotaExceeded = "quota_exceeded"
    case network = "network"
    case syncError = "sync_error"
}

enum MemoCloudSyncError: Error, Equatable, Sendable {
    case failure(MemoCloudSyncFailureCode)
}

enum MemoCloudSyncState: Equatable, Sendable {
    case disabled
    case locked
    case idle(lastSyncedAt: Date?)
    case syncing
    case accountUnavailable(MemoCloudAccountStatus)
    case error(MemoCloudSyncFailureCode)
}

enum MemoCloudPendingOperation: String, Sendable {
    case save
    case delete
}

enum MemoCloudRecordChange: Hashable, Sendable {
    case save(UUID)
    case delete(UUID)

    var id: UUID {
        switch self {
        case .save(let id), .delete(let id): return id
        }
    }

    var operation: MemoCloudPendingOperation {
        switch self {
        case .save: return .save
        case .delete: return .delete
        }
    }
}

enum MemoCloudRecordSaveFailureKind: Equatable, Sendable {
    case zoneNotFound
    case serverRecordChanged
    case userDeletedZone
    case other
}

struct MemoCloudRecordSaveFailure: Equatable, Sendable {
    let id: UUID
    let serverRecord: SyncedMemoPayload?
    let failureCode: MemoCloudSyncFailureCode
    var kind: MemoCloudRecordSaveFailureKind = .other
}

enum MemoCloudZoneDeletion: Equatable, Sendable {
    case purged
    case deleted
    case encryptedDataReset
}

struct MemoCloudRecordDeleteFailure: Equatable, Sendable {
    let id: UUID
    let failureCode: MemoCloudSyncFailureCode
}

enum MemoCloudTransportEvent: Equatable, Sendable {
    case fetchStarted
    case fetchFinished
    case sendStarted
    case stateUpdated(Data)
    case accountChanged(MemoCloudAccountChangeReason)
    case zoneDeleted(MemoCloudZoneDeletion)
    case fetchedRecords([SyncedMemoPayload])
    case fetchedDeletions([UUID])
    case savedRecords([SyncedMemoPayload])
    case deletedRecords([UUID])
    case failedRecordSaves([MemoCloudRecordSaveFailure])
    case failedRecordDeletes([MemoCloudRecordDeleteFailure])
    case syncCompleted(Date)
    case syncFailed(MemoCloudSyncFailureCode)
}

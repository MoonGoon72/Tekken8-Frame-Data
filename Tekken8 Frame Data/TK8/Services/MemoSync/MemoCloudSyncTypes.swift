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

enum MemoCloudRecordChange: Equatable, Sendable {
    case save(UUID)
    case delete(UUID)
}

struct MemoCloudRecordSaveFailure: Equatable, Sendable {
    let id: UUID
    let serverRecord: SyncedMemoPayload?
    let failureCode: MemoCloudSyncFailureCode
}

enum MemoCloudTransportEvent: Equatable, Sendable {
    case stateUpdated(Data)
    case accountChanged(MemoCloudAccountChangeReason)
    case fetchedRecords([SyncedMemoPayload])
    case fetchedDeletions([UUID])
    case savedRecords([SyncedMemoPayload])
    case deletedRecords([UUID])
    case failedRecordSaves([MemoCloudRecordSaveFailure])
    case syncCompleted(Date)
    case syncFailed(MemoCloudSyncFailureCode)
}

import Foundation

struct MemoCloudMergeOutcome: Equatable, Sendable {
    let merged: SyncedMemoPayload
    let didChangeLocal: Bool
    let shouldPushToCloud: Bool
}

enum MemoCloudSyncMerge {
    static func merge(local: SyncedMemoPayload, remote: SyncedMemoPayload) -> MemoCloudMergeOutcome {
        let localWinsContent = local.updatedAt > remote.updatedAt
        let contentSource = localWinsContent ? local : remote

        let localPinDate = local.pinUpdatedAt ?? local.updatedAt
        let remotePinDate = remote.pinUpdatedAt ?? remote.updatedAt
        let localWinsPin: Bool
        if localPinDate != remotePinDate {
            localWinsPin = localPinDate > remotePinDate
        } else {
            localWinsPin = localWinsContent
        }
        let mergedIsPinned = localWinsPin ? local.isPinned : remote.isPinned
        let mergedPinUpdatedAt = localWinsPin ? localPinDate : remotePinDate

        let merged = SyncedMemoPayload(
            id: local.id,
            characterName: contentSource.characterName,
            title: contentSource.title,
            body: contentSource.body,
            isPinned: mergedIsPinned,
            updatedAt: contentSource.updatedAt,
            pinUpdatedAt: mergedPinUpdatedAt,
            cloudSystemFields: remote.cloudSystemFields ?? local.cloudSystemFields
        )

        let didChangeLocal =
            merged.characterName != local.characterName ||
            merged.title != local.title ||
            merged.body != local.body ||
            merged.isPinned != local.isPinned ||
            merged.updatedAt != local.updatedAt ||
            merged.pinUpdatedAt != local.pinUpdatedAt

        let shouldPushToCloud =
            merged.characterName != remote.characterName ||
            merged.title != remote.title ||
            merged.body != remote.body ||
            merged.isPinned != remote.isPinned ||
            merged.updatedAt != remote.updatedAt ||
            merged.pinUpdatedAt != (remote.pinUpdatedAt ?? remote.updatedAt)

        return MemoCloudMergeOutcome(
            merged: merged,
            didChangeLocal: didChangeLocal,
            shouldPushToCloud: shouldPushToCloud
        )
    }
}

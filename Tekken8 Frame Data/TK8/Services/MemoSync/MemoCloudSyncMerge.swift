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

        let didChangeLocal = !merged.hasSameRevision(as: local)
        var normalizedRemote = remote
        normalizedRemote.pinUpdatedAt = remotePinDate
        let shouldPushToCloud = !merged.hasSameRevision(as: normalizedRemote)

        return MemoCloudMergeOutcome(
            merged: merged,
            didChangeLocal: didChangeLocal,
            shouldPushToCloud: shouldPushToCloud
        )
    }
}

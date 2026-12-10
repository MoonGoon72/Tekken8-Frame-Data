import Foundation

enum MemoCloudMetadataReset: String {
    case purge
    case accountSwitch
}

@MainActor
protocol MemoCloudSyncPreferenceStore: AnyObject {
    var isSyncEnabled: Bool { get set }
    var pendingMetadataReset: MemoCloudMetadataReset? { get set }
    var stateSerialization: Data? { get set }
    var lastSyncedAt: Date? { get set }
    var hasCompletedInitialSync: Bool { get set }
    var pendingSaveIDs: Set<UUID> { get set }
    var pendingDeleteIDs: Set<UUID> { get set }
    var appliedReplayDeletionIDs: Set<UUID> { get set }
}

@MainActor
final class UserDefaultsMemoCloudSyncPreferenceStore: MemoCloudSyncPreferenceStore {
    private let manager: UserDefaultsManageable

    init(manager: UserDefaultsManageable) {
        self.manager = manager
    }

    var isSyncEnabled: Bool {
        get { (try? manager.fetch(Bool.self, forKey: Key.syncEnabled)) ?? true }
        set { try? manager.update(newValue, forKey: Key.syncEnabled) }
    }

    var pendingMetadataReset: MemoCloudMetadataReset? {
        get {
            (try? manager.fetch(OptionalBox<String>.self, forKey: Key.pendingMetadataReset))?
                .value.flatMap(MemoCloudMetadataReset.init(rawValue:))
        }
        set { try? manager.update(OptionalBox(value: newValue?.rawValue), forKey: Key.pendingMetadataReset) }
    }

    var stateSerialization: Data? {
        get { (try? manager.fetch(OptionalBox<Data>.self, forKey: Key.stateSerialization))?.value }
        set { try? manager.update(OptionalBox(value: newValue), forKey: Key.stateSerialization) }
    }

    var lastSyncedAt: Date? {
        get { (try? manager.fetch(OptionalBox<Date>.self, forKey: Key.lastSyncedAt))?.value }
        set { try? manager.update(OptionalBox(value: newValue), forKey: Key.lastSyncedAt) }
    }

    var hasCompletedInitialSync: Bool {
        get { (try? manager.fetch(Bool.self, forKey: Key.hasCompletedInitialSync)) ?? false }
        set { try? manager.update(newValue, forKey: Key.hasCompletedInitialSync) }
    }

    var pendingSaveIDs: Set<UUID> {
        get {
            let raw = (try? manager.fetch([String].self, forKey: Key.pendingSaveIDs)) ?? []
            return Set(raw.compactMap(UUID.init(uuidString:)))
        }
        set {
            let sorted = newValue.map(\.uuidString).sorted()
            try? manager.update(sorted, forKey: Key.pendingSaveIDs)
        }
    }

    var pendingDeleteIDs: Set<UUID> {
        get {
            let raw = (try? manager.fetch([String].self, forKey: Key.pendingDeleteIDs)) ?? []
            return Set(raw.compactMap(UUID.init(uuidString:)))
        }
        set {
            let sorted = newValue.map(\.uuidString).sorted()
            try? manager.update(sorted, forKey: Key.pendingDeleteIDs)
        }
    }

    var appliedReplayDeletionIDs: Set<UUID> {
        get {
            let raw = (try? manager.fetch([String].self, forKey: Key.appliedReplayDeletionIDs)) ?? []
            return Set(raw.compactMap(UUID.init(uuidString:)))
        }
        set {
            let sorted = newValue.map(\.uuidString).sorted()
            try? manager.update(sorted, forKey: Key.appliedReplayDeletionIDs)
        }
    }

    private struct OptionalBox<Value: Codable>: Codable {
        let value: Value?
    }

    private enum Key {
        static let syncEnabled = "memo_icloud_sync_enabled"
        static let pendingMetadataReset = "memo_icloud_pending_metadata_reset"
        static let stateSerialization = "memo_icloud_sync_state"
        static let lastSyncedAt = "memo_icloud_last_synced_at"
        static let hasCompletedInitialSync = "memo_icloud_has_completed_initial_sync"
        static let pendingSaveIDs = "memo_icloud_pending_save_ids"
        static let pendingDeleteIDs = "memo_icloud_pending_delete_ids"
        static let appliedReplayDeletionIDs = "memo_icloud_applied_replay_deletion_ids"
    }
}

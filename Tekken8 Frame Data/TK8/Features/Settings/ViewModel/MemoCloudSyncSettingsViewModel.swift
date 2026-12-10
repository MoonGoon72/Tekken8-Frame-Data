import Combine
import Foundation

@MainActor
final class MemoCloudSyncSettingsViewModel {
    @Published private(set) var entitlement: AdRemovalEntitlement
    @Published private(set) var syncState: MemoCloudSyncState
    @Published private(set) var isSyncEnabled: Bool
    @Published private(set) var isSyncingNow = false

    private let syncService: any MemoCloudSyncing
    private let purchases: any AdRemovalPurchasing
    private let analytics: AnalyticsClient
    private var subscriptions = Set<AnyCancellable>()

    init(
        syncService: any MemoCloudSyncing,
        purchases: any AdRemovalPurchasing,
        analytics: AnalyticsClient
    ) {
        self.syncService = syncService
        self.purchases = purchases
        self.analytics = analytics
        self.entitlement = purchases.state.entitlement
        self.syncState = syncService.syncState
        self.isSyncEnabled = syncService.isUserSyncEnabled

        purchases.statePublisher
            .map(\.entitlement)
            .removeDuplicates()
            .sink { [weak self] entitlement in
                self?.entitlement = entitlement
            }
            .store(in: &subscriptions)

        syncService.syncStatePublisher
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self else { return }
                self.syncState = state
                self.isSyncEnabled = self.syncService.isUserSyncEnabled
            }
            .store(in: &subscriptions)
    }

    var isUnlocked: Bool {
        entitlement == .adFree
    }

    var canSyncNow: Bool {
        isUnlocked && isSyncEnabled && !isSyncingNow && syncState != .syncing
    }

    var settingsRowSummary: String {
        guard isUnlocked else {
            switch entitlement {
            case .checking: return "Checking…".localized()
            case .unknown: return "Attention needed".localized()
            case .notPurchased, .adFree: return "TK8 Pro".localized()
            }
        }
        switch syncState {
        case .disabled: return "Off".localized()
        case .locked: return "TK8 Pro".localized()
        case .syncing: return "Syncing…".localized()
        case .idle: return "On".localized()
        case .accountUnavailable: return "iCloud unavailable".localized()
        case .error(.network): return "Waiting for network".localized()
        case .error(.quotaExceeded): return "iCloud storage full".localized()
        case .error(.noAccount): return "iCloud unavailable".localized()
        case .error(.syncError): return "Attention needed".localized()
        }
    }

    var statusSymbolName: String {
        guard isUnlocked else { return "lock.icloud" }
        switch syncState {
        case .disabled: return "icloud.slash"
        case .locked: return "lock.icloud"
        case .syncing: return "arrow.triangle.2.circlepath.icloud"
        case .idle: return "checkmark.icloud"
        case .accountUnavailable, .error: return "exclamationmark.icloud"
        }
    }

    var statusTitle: String {
        guard isUnlocked else {
            switch entitlement {
            case .checking: return "Checking TK8 Pro…".localized()
            case .unknown: return "Unable to verify TK8 Pro".localized()
            case .notPurchased, .adFree: return "Available with TK8 Pro".localized()
            }
        }
        switch syncState {
        case .disabled:
            return "iCloud sync is off".localized()
        case .locked:
            return "Available with TK8 Pro".localized()
        case .syncing:
            return "Syncing with iCloud…".localized()
        case .idle(let lastSyncedAt):
            return (lastSyncedAt != nil ? "Synced with iCloud" : "Ready to sync").localized()
        case .accountUnavailable(let status):
            return (status == .noAccount ? "Not signed in to iCloud" : "iCloud unavailable").localized()
        case .error(let code):
            switch code {
            case .noAccount: return "Not signed in to iCloud".localized()
            case .quotaExceeded: return "iCloud storage is full".localized()
            case .network: return "Offline — waiting to sync".localized()
            case .syncError: return "Sync failed".localized()
            }
        }
    }

    var statusDetail: String {
        guard isUnlocked else {
            switch entitlement {
            case .checking:
                return "Checking your purchase status.".localized()
            case .unknown:
                return "Check or restore your purchase in TK8 Pro.".localized()
            case .notPurchased, .adFree:
                return "Automatically sync memos across your Apple devices with TK8 Pro. Manual .tk8memos backup remains free.".localized()
            }
        }
        switch syncState {
        case .disabled:
            return "Memos stay saved on this device. Existing iCloud memos are not deleted.".localized()
        case .locked:
            return "Automatically sync memos across your Apple devices with TK8 Pro. Manual .tk8memos backup remains free.".localized()
        case .syncing:
            return "Updating your memos across devices.".localized()
        case .idle(let lastSyncedAt):
            if let lastSyncedAt {
                let formatted = DateFormatter.localizedString(from: lastSyncedAt, dateStyle: .short, timeStyle: .short)
                return String(format: "Last synced: %@".localized(), formatted)
            }
            return "Your memos sync automatically across your Apple devices.".localized()
        case .accountUnavailable(let status):
            if status == .noAccount {
                return "Sign in to iCloud in the iOS Settings app to sync your memos.".localized()
            }
            return "Check your iCloud settings and try syncing again.".localized()
        case .error(let code):
            switch code {
            case .noAccount:
                return "Sign in to iCloud in the iOS Settings app to sync your memos.".localized()
            case .quotaExceeded:
                return "Free up iCloud storage in iOS Settings, then tap Sync Now.".localized()
            case .network:
                return "Your local memos are safe and will sync automatically when you're back online.".localized()
            case .syncError:
                return "Please try again in a moment.".localized()
            }
        }
    }

    func setSyncEnabled(_ enabled: Bool) {
        guard isUnlocked, enabled != isSyncEnabled else { return }
        isSyncEnabled = enabled
        syncService.setUserSyncEnabled(enabled)
        analytics.log(.memoICloudSyncToggled(enabled: enabled))
    }

    func syncNow() async {
        guard canSyncNow else { return }
        isSyncingNow = true
        defer { isSyncingNow = false }
        await syncService.syncNow()
    }

    func logScreenViewed() {
        analytics.log(.screenViewed(.memoICloudSettings))
    }

    func logUpsellTapped() {
        analytics.log(.memoICloudUpsellTapped(source: .settings))
    }
}

import Combine
import Foundation
import UIKit

@MainActor
protocol MemoCloudSyncing: AnyObject {
    var syncState: MemoCloudSyncState { get }
    var syncStatePublisher: AnyPublisher<MemoCloudSyncState, Never> { get }
    var remoteChangesPublisher: AnyPublisher<Void, Never> { get }
    var isUserSyncEnabled: Bool { get }
    func setUserSyncEnabled(_ enabled: Bool)
    func handleLocalChange(_ change: MemoLocalChange)
    func syncNow() async
    func notifyMemosRestored(_ ids: [UUID]) async
}

@MainActor
final class MemoCloudSyncService: MemoCloudSyncing, MemoCloudSyncTransportDelegate {
    @Published private(set) var syncState: MemoCloudSyncState
    var syncStatePublisher: AnyPublisher<MemoCloudSyncState, Never> { $syncState.eraseToAnyPublisher() }

    private let remoteChangesSubject = PassthroughSubject<Void, Never>()
    var remoteChangesPublisher: AnyPublisher<Void, Never> { remoteChangesSubject.eraseToAnyPublisher() }

    private let purchases: any AdRemovalPurchasing
    private let storage: any MemoSyncStorage
    private let transport: any MemoCloudSyncTransport
    private let preferences: any MemoCloudSyncPreferenceStore
    private let snapshotStore: (any MemoRecoverySnapshotStoring)?
    private let analytics: AnalyticsClient

    private var subscriptions = Set<AnyCancellable>()
    private var isTransportRunning = false
    private var isObserving = false
    private var lastLoggedFailureCode: MemoCloudSyncFailureCode?
    private var hasCapturedInitialSyncSnapshot = false
    private var isPerformingInitialSyncWithSnapshot = false

    var isUserSyncEnabled: Bool {
        preferences.isSyncEnabled
    }

    init(
        purchases: any AdRemovalPurchasing,
        storage: any MemoSyncStorage,
        transport: any MemoCloudSyncTransport,
        preferences: any MemoCloudSyncPreferenceStore,
        snapshotStore: (any MemoRecoverySnapshotStoring)? = nil,
        analytics: AnalyticsClient = NoOpAnalyticsClient(),
        startsAutomatically: Bool = true
    ) {
        self.purchases = purchases
        self.storage = storage
        self.transport = transport
        self.preferences = preferences
        self.snapshotStore = snapshotStore
        self.analytics = analytics
        self.syncState = preferences.isSyncEnabled ? .locked : .disabled
        self.transport.delegate = self

        if startsAutomatically {
            startObserving()
        }
    }

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        purchases.statePublisher
            .map(\.entitlement)
            .removeDuplicates()
            .sink { [weak self] entitlement in
                Task { @MainActor [weak self] in
                    await self?.reconcileActivation(entitlement: entitlement)
                }
            }
            .store(in: &subscriptions)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleDidBecomeActive()
                }
            }
            .store(in: &subscriptions)
    }

    func reconcileNow() async {
        await reconcileActivation(entitlement: purchases.state.entitlement)
    }

    func setUserSyncEnabled(_ enabled: Bool) {
        guard preferences.isSyncEnabled != enabled else { return }
        preferences.isSyncEnabled = enabled
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.reconcileActivation(entitlement: self.purchases.state.entitlement)
        }
    }

    func setUserSyncEnabledAndWait(_ enabled: Bool) async {
        preferences.isSyncEnabled = enabled
        await reconcileActivation(entitlement: purchases.state.entitlement)
    }

    func handleLocalChange(_ change: MemoLocalChange) {
        let isAuthorized = purchases.state.entitlement == .adFree && preferences.isSyncEnabled
        switch change {
        case .saved(let id), .updated(let id):
            var deletes = preferences.pendingDeleteIDs
            deletes.remove(id)
            preferences.pendingDeleteIDs = deletes

            guard isAuthorized else { return }
            var saves = preferences.pendingSaveIDs
            saves.insert(id)
            preferences.pendingSaveIDs = saves

            if isTransportRunning {
                Task { @MainActor [weak self] in
                    await self?.transport.schedulePendingChanges([.save(id)])
                }
            }

        case .deleted(let id):
            var saves = preferences.pendingSaveIDs
            saves.remove(id)
            preferences.pendingSaveIDs = saves

            guard isAuthorized else { return }
            var deletes = preferences.pendingDeleteIDs
            deletes.insert(id)
            preferences.pendingDeleteIDs = deletes

            if isTransportRunning {
                Task { @MainActor [weak self] in
                    await self?.transport.schedulePendingChanges([.delete(id)])
                }
            }
        }
    }

    func syncNow() async {
        let entitlement = purchases.state.entitlement
        guard preferences.isSyncEnabled, entitlement == .adFree else {
            await reconcileActivation(entitlement: entitlement)
            return
        }
        if !isTransportRunning {
            await reconcileActivation(entitlement: entitlement)
            return
        }
        await performSyncCycle()
    }

    func notifyMemosRestored(_ ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        for id in ids {
            handleLocalChange(.updated(id))
        }
        remoteChangesSubject.send(())
        if preferences.isSyncEnabled && purchases.state.entitlement == .adFree {
            await syncNow()
        }
    }

    // MARK: - MemoCloudSyncTransportDelegate

    func transport(_ transport: any MemoCloudSyncTransport, payloadForSaving id: UUID) -> SyncedMemoPayload? {
        try? storage.fetchPayload(id: id)
    }

    func transport(_ transport: any MemoCloudSyncTransport, didReceive event: MemoCloudTransportEvent) async {
        switch event {
        case .stateUpdated(let data):
            preferences.stateSerialization = data

        case .accountChanged(let reason):
            await handleAccountChange(reason)

        case .fetchedRecords(let remotePayloads):
            await applyFetchedRecords(remotePayloads)

        case .fetchedDeletions(let ids):
            applyFetchedDeletions(ids)

        case .savedRecords(let savedPayloads):
            var pendingSaves = preferences.pendingSaveIDs
            for payload in savedPayloads {
                try? storage.updateCloudSystemFields(payload.cloudSystemFields, for: payload.id)
                pendingSaves.remove(payload.id)
            }
            preferences.pendingSaveIDs = pendingSaves

        case .deletedRecords(let ids):
            var pendingDeletes = preferences.pendingDeleteIDs
            ids.forEach { pendingDeletes.remove($0) }
            preferences.pendingDeleteIDs = pendingDeletes

        case .failedRecordSaves(let failures):
            await handleFailedRecordSaves(failures)

        case .syncCompleted(let date):
            preferences.lastSyncedAt = date
            if isTransportRunning {
                updateSyncState(.idle(lastSyncedAt: date))
            }

        case .syncFailed(let code):
            if isTransportRunning {
                updateSyncState(.error(code))
            }
        }
    }

    // MARK: - Private lifecycle & merge logic

    private func updateSyncState(_ next: MemoCloudSyncState) {
        syncState = next
        switch next {
        case .error(let code):
            if lastLoggedFailureCode != code {
                lastLoggedFailureCode = code
                analytics.log(.memoICloudSyncFailed(failureCode: code))
            }
        case .accountUnavailable(.noAccount):
            if lastLoggedFailureCode != .noAccount {
                lastLoggedFailureCode = .noAccount
                analytics.log(.memoICloudSyncFailed(failureCode: .noAccount))
            }
        case .idle, .disabled, .locked:
            lastLoggedFailureCode = nil
        case .syncing, .accountUnavailable:
            break
        }
    }

    private func reconcileActivation(entitlement: AdRemovalEntitlement) async {
        guard preferences.isSyncEnabled else {
            if isTransportRunning {
                isTransportRunning = false
                await transport.stop()
            }
            updateSyncState(.disabled)
            return
        }

        guard entitlement == .adFree else {
            if isTransportRunning {
                isTransportRunning = false
                await transport.stop()
            }
            updateSyncState(.locked)
            return
        }

        if isTransportRunning { return }

        let accountStatus = await transport.accountStatus()
        guard accountStatus == .available else {
            updateSyncState(.accountUnavailable(accountStatus))
            return
        }

        updateSyncState(.syncing)
        isTransportRunning = true
        await transport.start(stateSerialization: preferences.stateSerialization)

        var capturedInitialSnapshot = false
        if !preferences.hasCompletedInitialSync {
            if !hasCapturedInitialSyncSnapshot {
                capturedInitialSnapshot = captureSnapshotIfNeeded(reason: .beforeInitialSync)
                if capturedInitialSnapshot {
                    hasCapturedInitialSyncSnapshot = true
                }
            }
            enqueueUnsyncedLocalMemosForInitialMerge()
        }
        isPerformingInitialSyncWithSnapshot = capturedInitialSnapshot
        defer { isPerformingInitialSyncWithSnapshot = false }
        await performSyncCycle()
    }

    private func handleDidBecomeActive() async {
        guard preferences.isSyncEnabled, purchases.state.entitlement == .adFree else { return }
        if !isTransportRunning {
            await reconcileActivation(entitlement: .adFree)
            return
        }
        do {
            try await transport.fetchChanges()
            let now = Date()
            preferences.lastSyncedAt = now
            updateSyncState(.idle(lastSyncedAt: now))
        } catch {
            updateSyncState(.error(mapFailureCode(error)))
        }
    }

    private func enqueueUnsyncedLocalMemosForInitialMerge() {
        guard let localMemos = try? storage.fetchAllPayloads() else { return }
        let deletes = preferences.pendingDeleteIDs
        var saves = preferences.pendingSaveIDs
        for memo in localMemos where !deletes.contains(memo.id) {
            saves.insert(memo.id)
        }
        preferences.pendingSaveIDs = saves
    }

    private func performSyncCycle() async {
        updateSyncState(.syncing)
        do {
            try await transport.fetchChanges()
            let changes = makePendingChanges()
            if !changes.isEmpty {
                await transport.schedulePendingChanges(changes)
            }
            try await transport.sendChanges()
            let now = Date()
            preferences.hasCompletedInitialSync = true
            hasCapturedInitialSyncSnapshot = false
            preferences.lastSyncedAt = now
            updateSyncState(.idle(lastSyncedAt: now))
        } catch {
            updateSyncState(.error(mapFailureCode(error)))
        }
    }

    private func makePendingChanges() -> [MemoCloudRecordChange] {
        let saves = preferences.pendingSaveIDs.sorted { $0.uuidString < $1.uuidString }.map(MemoCloudRecordChange.save)
        let deletes = preferences.pendingDeleteIDs.sorted { $0.uuidString < $1.uuidString }.map(MemoCloudRecordChange.delete)
        return saves + deletes
    }

    private func applyFetchedRecords(_ remotePayloads: [SyncedMemoPayload]) async {
        var didModifyVisibleMemos = false
        var reschedules: [MemoCloudRecordChange] = []
        var pendingSaves = preferences.pendingSaveIDs
        let pendingDeletes = preferences.pendingDeleteIDs

        if !isPerformingInitialSyncWithSnapshot {
            let willOverwriteExistingLocal = remotePayloads.contains { remote in
                guard !pendingDeletes.contains(remote.id),
                      let local = try? storage.fetchPayload(id: remote.id) else {
                    return false
                }
                return MemoCloudSyncMerge.merge(local: local, remote: remote).didChangeLocal
            }
            if willOverwriteExistingLocal {
                captureSnapshotIfNeeded(reason: .beforeRemoteChange)
            }
        }

        for remote in remotePayloads {
            guard !pendingDeletes.contains(remote.id) else { continue }
            let local = try? storage.fetchPayload(id: remote.id)
            if let local {
                let outcome = MemoCloudSyncMerge.merge(local: local, remote: remote)
                if (try? storage.upsertRemotePayload(outcome.merged)) != nil {
                    if outcome.shouldPushToCloud {
                        pendingSaves.insert(local.id)
                        reschedules.append(.save(local.id))
                    } else {
                        pendingSaves.remove(remote.id)
                    }
                    if outcome.didChangeLocal {
                        didModifyVisibleMemos = true
                    }
                }
            } else {
                if (try? storage.upsertRemotePayload(remote)) != nil {
                    pendingSaves.remove(remote.id)
                    didModifyVisibleMemos = true
                }
            }
        }

        preferences.pendingSaveIDs = pendingSaves
        preferences.pendingDeleteIDs = pendingDeletes

        if !reschedules.isEmpty, isTransportRunning {
            await transport.schedulePendingChanges(reschedules)
        }
        if didModifyVisibleMemos {
            remoteChangesSubject.send(())
        }
    }

    private func applyFetchedDeletions(_ ids: [UUID]) {
        if !isPerformingInitialSyncWithSnapshot {
            let willDeleteExistingLocal = ids.contains { (try? storage.fetchPayload(id: $0)) != nil }
            if willDeleteExistingLocal {
                captureSnapshotIfNeeded(reason: .beforeRemoteChange)
            }
        }

        var didDeleteAny = false
        var pendingSaves = preferences.pendingSaveIDs
        var pendingDeletes = preferences.pendingDeleteIDs

        for id in ids {
            if (try? storage.deleteLocalMemo(id: id)) == true {
                didDeleteAny = true
            }
            pendingSaves.remove(id)
            pendingDeletes.remove(id)
        }

        preferences.pendingSaveIDs = pendingSaves
        preferences.pendingDeleteIDs = pendingDeletes

        if didDeleteAny {
            remoteChangesSubject.send(())
        }
    }

    private func handleFailedRecordSaves(_ failures: [MemoCloudRecordSaveFailure]) async {
        var serverRecordsToMerge: [SyncedMemoPayload] = []
        var nonConflictError: MemoCloudSyncFailureCode?

        for failure in failures {
            if let serverRecord = failure.serverRecord {
                serverRecordsToMerge.append(serverRecord)
            } else {
                nonConflictError = failure.failureCode
            }
        }

        if !serverRecordsToMerge.isEmpty {
            await applyFetchedRecords(serverRecordsToMerge)
        }
        if let nonConflictError, isTransportRunning {
            updateSyncState(.error(nonConflictError))
        }
    }

    private func handleAccountChange(_ reason: MemoCloudAccountChangeReason) async {
        switch reason {
        case .signOut:
            if isTransportRunning {
                isTransportRunning = false
                await transport.stop()
            }
            updateSyncState(.accountUnavailable(.noAccount))

        case .switchAccounts:
            if isTransportRunning {
                isTransportRunning = false
                await transport.stop()
            }
            preferences.stateSerialization = nil
            preferences.hasCompletedInitialSync = false
            hasCapturedInitialSyncSnapshot = false
            preferences.pendingSaveIDs = []
            preferences.pendingDeleteIDs = []
            try? storage.clearAllCloudSystemFields()
            await reconcileActivation(entitlement: purchases.state.entitlement)

        case .signIn:
            await reconcileActivation(entitlement: purchases.state.entitlement)
        }
    }

    @discardableResult
    private func captureSnapshotIfNeeded(reason: MemoRecoverySnapshotReason) -> Bool {
        guard let snapshotStore,
              let payloads = try? storage.fetchAllPayloads(),
              !payloads.isEmpty else {
            return false
        }
        return (try? snapshotStore.saveSnapshot(memos: payloads.map(\.memo), reason: reason)) != nil
    }

    private func mapFailureCode(_ error: Error) -> MemoCloudSyncFailureCode {
        if let syncError = error as? MemoCloudSyncError, case .failure(let code) = syncError {
            return code
        }
        return .syncError
    }
}

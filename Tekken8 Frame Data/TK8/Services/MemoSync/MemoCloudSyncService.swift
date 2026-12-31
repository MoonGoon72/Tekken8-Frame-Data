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
    private var activationGeneration: UInt64 = 0
    private var stopTask: Task<Void, Never>?
    private var queuedLocalChangeIDs = Set<UUID>()
    private var localChangeFlushTask: Task<Void, Never>?
    private var cycleGeneration: UInt64?
    private var initialSnapshotID: UUID?
    private var initialSnapshotPayloadsByID: [UUID: SyncedMemoPayload]?
    private var cycleFailure: MemoCloudSyncFailureCode?
    private enum CursorReplay { case nextFetch, restart }
    private var cursorReplay: CursorReplay?
    private var needsCursorReplay: Bool { cursorReplay != nil }
    private var isFetching = false
    private var isAwaitingFetchReturn = false
    private var candidateCursor: Data?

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
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.reconcileNow()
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
        await reconcileActivation()
    }

    func setUserSyncEnabled(_ enabled: Bool) {
        guard preferences.isSyncEnabled != enabled else { return }
        preferences.isSyncEnabled = enabled
        activationGeneration &+= 1
        if !enabled {
            deactivate(as: .disabled)
            return
        }
        Task { @MainActor [weak self] in
            await self?.reconcileNow()
        }
    }

    func setUserSyncEnabledAndWait(_ enabled: Bool) async {
        preferences.isSyncEnabled = enabled
        await reconcileNow()
    }

    func handleLocalChange(_ change: MemoLocalChange) {
        guard canSend else { return }
        let id: UUID
        switch change {
        case .saved(let value), .updated(let value), .deleted(let value): id = value
        }
        queuedLocalChangeIDs.insert(id)
        guard localChangeFlushTask == nil else { return }

        let generation = activationGeneration
        localChangeFlushTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, isCurrent(generation) else { return }
            let ids = queuedLocalChangeIDs
            queuedLocalChangeIDs.removeAll()
            localChangeFlushTask = nil
            guard canSend else { return }
            do {
                let changes = try storage.fetchPendingChanges(ids: ids)
                await transport.schedulePendingChanges(changes)
            } catch {
                recordFailure(.syncError)
            }
        }
    }

    func syncNow() async {
        if !isAuthorized || !isTransportRunning || needsCursorReplay {
            await reconcileNow()
        } else {
            await performSyncCycle(generation: activationGeneration)
        }
    }

    func notifyMemosRestored(_ ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        remoteChangesSubject.send(())
        if isAuthorized {
            await syncNow()
        }
    }

    // MARK: - MemoCloudSyncTransportDelegate

    func pendingRecordChanges(for transport: any MemoCloudSyncTransport) -> Set<MemoCloudRecordChange>? {
        guard canSend else { return nil }
        do {
            return Set(try storage.fetchPendingChanges())
        } catch {
            recordFailure(.syncError)
            return nil
        }
    }

    func transport(_ transport: any MemoCloudSyncTransport, payloadForSaving id: UUID) -> SyncedMemoPayload? {
        guard canSend else { return nil }
        do {
            guard try storage.hasPendingChange(.save(id)) else { return nil }
            return try storage.fetchPayload(id: id)
        } catch {
            recordFailure(.syncError)
            return nil
        }
    }

    func transport(_ transport: any MemoCloudSyncTransport, didReceive event: MemoCloudTransportEvent) async {
        guard isAuthorized, isTransportRunning else { return }
        if case .accountChanged(let reason) = event {
            await handleAccountChange(reason)
            return
        }
        if cursorReplay == .nextFetch, case .fetchStarted = event {
            cursorReplay = nil
        }
        guard !needsCursorReplay else { return }

        let generation = activationGeneration
        do {
            switch event {
            case .fetchStarted:
                if cycleGeneration == nil { cycleFailure = nil }
                isFetching = true
                candidateCursor = nil

            case .fetchFinished:
                if !isAwaitingFetchReturn {
                    commitFetchCursor()
                    if canSend {
                        await transport.schedulePendingChanges(try storage.fetchPendingChanges())
                    }
                }

            case .sendStarted:
                if cycleGeneration == nil, !isFetching { cycleFailure = nil }

            case .stateUpdated(let data):
                if isFetching {
                    candidateCursor = data
                } else {
                    preferences.stateSerialization = data
                }

            case .accountChanged:
                break

            case .zoneDeleted(let reason):
                if reason == .purged {
                    pauseAfterPurge()
                } else {
                    try await rebuildZone(generation: generation)
                }

            case .fetchedRecords(let remotePayloads):
                try await applyFetchedRecords(remotePayloads, generation: generation)

            case .fetchedDeletions(let ids):
                try applyFetchedDeletions(ids)

            case .savedRecords(let savedPayloads):
                for payload in savedPayloads {
                    try storage.updateCloudSystemFields(payload.cloudSystemFields, for: payload.id)
                    // An acknowledgement for an older edit must leave its newer
                    // revision queued, even when both operations are saves.
                    if let local = try storage.fetchPayload(id: payload.id),
                       local.hasSameRevision(as: payload) {
                        try storage.removePendingChanges(ids: [payload.id], matching: .save)
                    }
                }

            case .deletedRecords(let ids):
                try storage.removePendingChanges(ids: ids, matching: .delete)

            case .failedRecordSaves(let failures):
                try await handleFailedRecordSaves(failures, generation: generation)

            case .failedRecordDeletes(let failures):
                if let failure = failures.first { recordFailure(failure.failureCode) }

            case .syncCompleted(let date):
                guard cycleGeneration == nil, cycleFailure == nil else { return }
                preferences.lastSyncedAt = date
                updateSyncState(.idle(lastSyncedAt: date))

            case .syncFailed(let code):
                recordFailure(code, replayCursor: isFetching)
            }
        } catch {
            guard isCurrent(generation), isTransportRunning else { return }
            recordFailure(.syncError, replayCursor: true)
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

    private var isAuthorized: Bool {
        preferences.isSyncEnabled && purchases.state.entitlement == .adFree
    }

    private var canSend: Bool {
        isAuthorized && isTransportRunning && !isFetching && !needsCursorReplay
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        generation == activationGeneration && isAuthorized
    }

    private func deactivate(as state: MemoCloudSyncState) {
        localChangeFlushTask?.cancel()
        localChangeFlushTask = nil
        queuedLocalChangeIDs.removeAll()
        activationGeneration &+= 1
        cycleGeneration = nil
        isAwaitingFetchReturn = false
        isFetching = false
        candidateCursor = nil
        if isTransportRunning {
            isTransportRunning = false
            let transport = self.transport
            stopTask = Task { await transport.stop() }
        }
        updateSyncState(state)
    }

    private func reconcileActivation() async {
        guard isAuthorized else {
            deactivate(as: preferences.isSyncEnabled ? .locked : .disabled)
            await stopTask?.value
            return
        }

        if isTransportRunning {
            guard needsCursorReplay else { return }
            deactivate(as: .syncing)
        } else {
            activationGeneration &+= 1
        }

        let generation = activationGeneration
        await stopTask?.value
        guard isCurrent(generation) else { return }
        stopTask = nil

        let accountStatus = await transport.accountStatus()
        guard isCurrent(generation) else { return }
        guard accountStatus == .available else {
            updateSyncState(.accountUnavailable(accountStatus))
            return
        }

        cycleFailure = nil
        cursorReplay = nil
        isFetching = true
        updateSyncState(.syncing)
        do {
            try finishMetadataReset()
            try migrateLegacyOutbox()
            if !preferences.hasCompletedInitialSync {
                try enqueueUnsyncedLocalMemosForInitialMerge()
            }
        } catch {
            isFetching = false
            recordFailure(.syncError)
            return
        }

        isTransportRunning = true
        cycleGeneration = generation
        await transport.start(stateSerialization: preferences.stateSerialization)
        guard isCurrent(generation), isTransportRunning else { return }
        cycleGeneration = nil
        await performSyncCycle(generation: generation)
    }

    func handleDidBecomeActive() async {
        guard isAuthorized else { return }
        await syncNow()
    }

    private func migrateLegacyOutbox() throws {
        let deletes = preferences.pendingDeleteIDs
        let saves = preferences.pendingSaveIDs.subtracting(deletes)
        guard !saves.isEmpty || !deletes.isEmpty else { return }

        let existing = Set(try storage.fetchPendingChanges().map(\.id))
        var migrated: [MemoCloudRecordChange] = []
        for id in saves.union(deletes).subtracting(existing) {
            // The local store can be newer than the legacy defaults.
            if try storage.fetchPayload(id: id) != nil {
                migrated.append(.save(id))
            } else if deletes.contains(id) {
                migrated.append(.delete(id))
            }
        }
        if !migrated.isEmpty { try storage.upsertPendingChanges(migrated) }
        preferences.pendingSaveIDs = []
        preferences.pendingDeleteIDs = []
    }

    private func enqueueUnsyncedLocalMemosForInitialMerge() throws {
        let localMemos = try storage.fetchAllPayloads()
        if initialSnapshotID == nil,
           let id = try captureSnapshot(reason: .beforeInitialSync, payloads: localMemos) {
            initialSnapshotID = id
            initialSnapshotPayloadsByID = Dictionary(uniqueKeysWithValues: localMemos.map { ($0.id, $0) })
        }
        try enqueueLocalSaves(localMemos)
    }

    private func enqueueLocalSaves(_ localMemos: [SyncedMemoPayload]) throws {
        let existing = Set(try storage.fetchPendingChanges().map(\.id))
        let changes = localMemos.filter { !existing.contains($0.id) }.map { MemoCloudRecordChange.save($0.id) }
        if !changes.isEmpty { try storage.upsertPendingChanges(changes) }
    }

    private func performSyncCycle(generation: UInt64) async {
        guard isCurrent(generation), isTransportRunning, cycleGeneration == nil else { return }
        cycleGeneration = generation
        defer {
            if cycleGeneration == generation { cycleGeneration = nil }
        }
        cycleFailure = nil
        candidateCursor = nil
        isFetching = true
        isAwaitingFetchReturn = true
        updateSyncState(.syncing)

        do {
            try await transport.fetchChanges()
            guard isCurrent(generation), isTransportRunning else { return }
            isAwaitingFetchReturn = false
            commitFetchCursor()
            guard cycleFailure == nil else { return }
            let changes = try storage.fetchPendingChanges()
            if !changes.isEmpty {
                await transport.schedulePendingChanges(changes)
                guard isCurrent(generation), isTransportRunning, cycleFailure == nil else { return }
            }
            try await transport.sendChanges()
            guard isCurrent(generation), isTransportRunning, cycleFailure == nil else { return }

            let now = Date()
            preferences.hasCompletedInitialSync = true
            initialSnapshotID = nil
            initialSnapshotPayloadsByID = nil
            preferences.lastSyncedAt = now
            updateSyncState(.idle(lastSyncedAt: now))
        } catch {
            guard isCurrent(generation), isTransportRunning else { return }
            recordFailure(cycleFailure ?? mapFailureCode(error), replayCursor: isFetching)
            if isAwaitingFetchReturn {
                isAwaitingFetchReturn = false
                isFetching = false
            }
        }
    }

    private func commitFetchCursor() {
        if cycleFailure == nil, !needsCursorReplay {
            if let data = candidateCursor {
                preferences.stateSerialization = data
            }
            preferences.appliedReplayDeletionIDs = []
        }
        candidateCursor = nil
        isFetching = false
    }

    private func recordFailure(_ code: MemoCloudSyncFailureCode, replayCursor: Bool = false) {
        if replayCursor {
            // A transport retry can resume after a network failure. Local apply failures
            // require a new engine using the last committed cursor.
            if cursorReplay != .restart {
                cursorReplay = code == .network ? .nextFetch : .restart
            }
            candidateCursor = nil
        }
        cycleFailure = code
        updateSyncState(.error(code))
    }

    private func applyFetchedRecords(_ remotePayloads: [SyncedMemoPayload], generation: UInt64) async throws {
        let pendingDeletes = Set(try storage.fetchPendingChanges().filter { $0.operation == .delete }.map(\.id))
        var overwrites: [SyncedMemoPayload] = []
        var writes: [MemoCloudMergeOutcome] = []
        for remote in remotePayloads where !pendingDeletes.contains(remote.id) {
            if let local = try storage.fetchPayload(id: remote.id) {
                let outcome = MemoCloudSyncMerge.merge(local: local, remote: remote)
                if outcome.didChangeLocal { overwrites.append(local) }
                writes.append(outcome)
            } else {
                writes.append(MemoCloudMergeOutcome(merged: remote, didChangeLocal: true, shouldPushToCloud: false))
            }
        }
        try protectLocalMemos(overwrites)

        var didModifyVisibleMemos = false
        var reschedules: [MemoCloudRecordChange] = []
        defer { if didModifyVisibleMemos { remoteChangesSubject.send(()) } }
        for write in writes {
            try storage.upsertRemotePayload(write.merged)
            didModifyVisibleMemos = didModifyVisibleMemos || write.didChangeLocal
            if write.shouldPushToCloud {
                reschedules.append(.save(write.merged.id))
            } else {
                try storage.removePendingChanges(ids: [write.merged.id], matching: .save)
            }
        }
        if !reschedules.isEmpty {
            try storage.upsertPendingChanges(reschedules)
            if isCurrent(generation), canSend {
                await transport.schedulePendingChanges(reschedules)
            }
        }
    }

    private func applyFetchedDeletions(_ ids: [UUID]) throws {
        let alreadyApplied = preferences.appliedReplayDeletionIDs
        let remainingIDs = ids.filter { !alreadyApplied.contains($0) }
        guard !remainingIDs.isEmpty else { return }
        let locals = try remainingIDs.compactMap { try storage.fetchPayload(id: $0) }
        try protectLocalMemos(locals)

        var didDeleteAny = false
        defer { if didDeleteAny { remoteChangesSubject.send(()) } }
        for id in remainingIDs {
            if try storage.applyRemoteDeletion(id: id) { didDeleteAny = true }
            preferences.appliedReplayDeletionIDs.insert(id)
        }
    }

    private func handleFailedRecordSaves(_ failures: [MemoCloudRecordSaveFailure], generation: UInt64) async throws {
        if failures.contains(where: { $0.kind == .userDeletedZone }) {
            pauseAfterPurge()
            return
        }
        if failures.contains(where: { $0.kind == .zoneNotFound }) {
            try await rebuildZone(generation: generation)
        } else {
            try await applyFetchedRecords(failures.compactMap(\.serverRecord), generation: generation)
        }
        guard isCurrent(generation), isTransportRunning else { return }
        if let failure = failures.first(where: { $0.serverRecord == nil }) {
            recordFailure(failure.failureCode)
        }
    }

    private func rebuildZone(generation: UInt64) async throws {
        try storage.clearAllCloudSystemFields()
        try enqueueLocalSaves(storage.fetchAllPayloads())
        transport.recreateZone()
        if isCurrent(generation), canSend {
            await transport.schedulePendingChanges(try storage.fetchPendingChanges())
        }
    }

    private func pauseAfterPurge() {
        preferences.isSyncEnabled = false
        // Stopping is deferred because this can be called from handleEvent.
        deactivate(as: .disabled)
        beginMetadataReset(.purge)
        do {
            try finishMetadataReset()
        } catch {
            updateSyncState(.error(.syncError))
        }
    }

    private func handleAccountChange(_ reason: MemoCloudAccountChangeReason) async {
        if reason == .signIn {
            // A running engine already knows which account has signed in.
            if !isTransportRunning { await reconcileNow() }
            return
        }

        deactivate(as: reason == .signOut ? .accountUnavailable(.noAccount) : .syncing)
        let generation = activationGeneration
        if reason == .switchAccounts {
            beginMetadataReset(.accountSwitch)
            do {
                try finishMetadataReset()
            } catch {
                recordFailure(.syncError)
                return
            }
        }
        await stopTask?.value
        guard isCurrent(generation), reason == .switchAccounts else { return }
        await reconcileNow()
    }

    private func beginMetadataReset(_ reason: MemoCloudMetadataReset) {
        preferences.pendingMetadataReset = reason
        preferences.stateSerialization = nil
        preferences.lastSyncedAt = nil
        preferences.hasCompletedInitialSync = false
        preferences.appliedReplayDeletionIDs = []
        initialSnapshotID = nil
        initialSnapshotPayloadsByID = nil
    }

    private func finishMetadataReset() throws {
        guard let reset = preferences.pendingMetadataReset else { return }
        if reset == .accountSwitch {
            try storage.clearAllPendingChanges()
            preferences.pendingSaveIDs = []
            preferences.pendingDeleteIDs = []
        }
        try storage.clearAllCloudSystemFields()
        preferences.stateSerialization = nil
        preferences.lastSyncedAt = nil
        preferences.hasCompletedInitialSync = false
        preferences.appliedReplayDeletionIDs = []
        initialSnapshotID = nil
        initialSnapshotPayloadsByID = nil
        preferences.pendingMetadataReset = nil
    }

    private func protectLocalMemos(_ locals: [SyncedMemoPayload]) throws {
        guard !locals.isEmpty, snapshotStore?.enforcesSnapshotBeforeMutation == true else { return }
        if let initialSnapshotPayloadsByID, let initialSnapshotID,
           locals.allSatisfy({ initialSnapshotPayloadsByID[$0.id]?.hasSameRevision(as: $0) == true }) {
            if try snapshotStore?.listSnapshots().contains(where: { $0.id == initialSnapshotID }) == true {
                return
            }
            self.initialSnapshotID = nil
            self.initialSnapshotPayloadsByID = nil
        }
        try captureSnapshot(reason: .beforeRemoteChange, payloads: storage.fetchAllPayloads())
    }

    @discardableResult
    private func captureSnapshot(reason: MemoRecoverySnapshotReason, payloads: [SyncedMemoPayload]) throws -> UUID? {
        guard let snapshotStore, snapshotStore.enforcesSnapshotBeforeMutation, !payloads.isEmpty else {
            return nil
        }
        guard let snapshot = try snapshotStore.saveSnapshot(memos: payloads.map(\.memo), reason: reason) else {
            throw MemoCloudSyncError.failure(.syncError)
        }
        return snapshot.id
    }

    private func mapFailureCode(_ error: Error) -> MemoCloudSyncFailureCode {
        if let syncError = error as? MemoCloudSyncError, case .failure(let code) = syncError {
            return code
        }
        return .syncError
    }
}

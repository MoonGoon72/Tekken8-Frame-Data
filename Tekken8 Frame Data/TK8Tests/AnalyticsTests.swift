//
//  AnalyticsTests.swift
//  TK8Tests
//

@testable import TK8
import XCTest

@MainActor
final class AnalyticsTests: XCTestCase {
    func test_debugBuildCollectsOnlyWhenDebugViewLaunchArgumentIsPresent() {
        XCTAssertFalse(TK8AnalyticsCollectionPolicy.shouldCollect(isDebugBuild: true, launchArguments: []))
        XCTAssertTrue(TK8AnalyticsCollectionPolicy.shouldCollect(
            isDebugBuild: true,
            launchArguments: [TK8AnalyticsCollectionPolicy.debugLaunchArgument]
        ))
        XCTAssertTrue(TK8AnalyticsCollectionPolicy.shouldCollect(isDebugBuild: false, launchArguments: []))
    }

    func test_searchTracker_debouncesFastInputAndKeepsLatestResult() {
        let analytics = RecordingAnalyticsClient()
        let scheduler = ManualAnalyticsScheduler()
        let sut = SearchAnalyticsTracker(
            scope: .moveList,
            analytics: analytics,
            scheduler: scheduler
        )

        sut.textDidChange(to: "jin")
        sut.resultsApplied(count: 4)
        sut.textDidChange(to: "kazuya")
        sut.resultsApplied(count: 2)
        scheduler.runPending()

        XCTAssertEqual(analytics.events, [
            .searchResults(scope: .moveList, queryLength: 6, resultCount: 2)
        ])
    }

    func test_searchTracker_doesNotLogEmptyOrCancelledSearch() {
        let analytics = RecordingAnalyticsClient()
        let scheduler = ManualAnalyticsScheduler()
        let sut = SearchAnalyticsTracker(
            scope: .characterList,
            analytics: analytics,
            scheduler: scheduler
        )

        sut.textDidChange(to: "   ")
        sut.resultsApplied(count: 0)
        sut.textDidChange(to: "jin")
        sut.resultsApplied(count: 1)
        sut.cancel()
        scheduler.runPending()

        XCTAssertTrue(analytics.events.isEmpty)
    }

    func test_searchTracker_deduplicatesSameConditionButAllowsReturningToIt() {
        let analytics = RecordingAnalyticsClient()
        let scheduler = ManualAnalyticsScheduler()
        let sut = SearchAnalyticsTracker(
            scope: .memoList,
            analytics: analytics,
            scheduler: scheduler
        )

        sut.textDidChange(to: "jin")
        sut.resultsApplied(count: 1)
        sut.textDidChange(to: "jin")
        sut.resultsApplied(count: 99)
        scheduler.runPending()

        sut.textDidChange(to: "kaz")
        sut.resultsApplied(count: 2)
        sut.textDidChange(to: "jin")
        sut.resultsApplied(count: 3)
        scheduler.runPending()

        XCTAssertEqual(analytics.events, [
            .searchResults(scope: .memoList, queryLength: 3, resultCount: 1),
            .searchResults(scope: .memoList, queryLength: 3, resultCount: 3)
        ])
    }

    func test_staleSnapshotCannotCompleteANewerSearchAttempt() {
        let analytics = RecordingAnalyticsClient()
        let scheduler = ManualAnalyticsScheduler()
        let sut = SearchAnalyticsTracker(scope: .moveList, analytics: analytics, scheduler: scheduler, characterID: "jin")
        sut.textDidChange(to: "a")
        let oldAttempt = sut.attemptID
        sut.textDidChange(to: "b")
        sut.resultsApplied(count: 100, for: oldAttempt)
        scheduler.runPending()
        XCTAssertTrue(analytics.events.isEmpty)
        sut.resultsApplied(count: 0, for: sut.attemptID)
        scheduler.runPending()
        XCTAssertEqual(analytics.events, [.searchResults(scope: .moveList, queryLength: 1, resultCount: 0, characterID: "jin")])
    }

    func test_snapshotCompletingAfterScreenExitDoesNotLog() {
        let analytics = RecordingAnalyticsClient()
        let scheduler = ManualAnalyticsScheduler()
        let sut = SearchAnalyticsTracker(scope: .memoList, analytics: analytics, scheduler: scheduler)
        sut.textDidChange(to: "a")
        let attempt = sut.attemptID
        sut.cancel()
        sut.resultsApplied(count: 3, for: attempt)
        scheduler.runPending()
        XCTAssertTrue(analytics.events.isEmpty)
    }

    func test_persistAcknowledgementSurvivesRefreshFailureButNotWriteFailure() {
        let repository = MockMemoRepository()
        let sut = MemoViewModel(memoRepository: repository)
        sut.filter(by: "match")
        repository.fetchError = NSError(domain: "test", code: 1)
        var acknowledged: [Memo] = []

        XCTAssertThrowsError(try sut.create(character: "jin", title: "match", body: "a", isPinned: false) {
            acknowledged.append($0)
        })
        XCTAssertEqual(acknowledged.count, 1)
        XCTAssertEqual(repository.memos, acknowledged)
        XCTAssertEqual(sut.memos, acknowledged)
        XCTAssertEqual(sut.filteredMemos, acknowledged)

        repository.saveError = NSError(domain: "test", code: 2)
        XCTAssertThrowsError(try sut.create(character: "jin", title: "match", body: "b", isPinned: false) {
            acknowledged.append($0)
        })
        XCTAssertEqual(acknowledged.count, 1)
        XCTAssertEqual(sut.filteredMemos, acknowledged)
    }

    func test_updateMissingMemoDoesNotAcknowledgePersistence() throws {
        let repository = MockMemoRepository()
        let sut = MemoViewModel(memoRepository: repository)
        let missingMemo = Memo(
            id: UUID(),
            characterName: "jin",
            title: "missing",
            body: "missing",
            isPinned: false,
            updatedAt: Date()
        )
        var persisted = 0

        let savedMemo = try sut.update(memo: missingMemo) { _ in
            persisted += 1
        }

        XCTAssertNil(savedMemo)
        XCTAssertEqual(persisted, 0)
        XCTAssertTrue(repository.memos.isEmpty)
    }

    func test_analyticsEventsUseStableNamesAndDoNotContainRawSearchText() {
        let searchEvent = TK8AnalyticsEvent.searchResults(
            scope: .characterList,
            queryLength: 12,
            resultCount: 0
        )

        XCTAssertEqual(searchEvent.name, "search_results")
        XCTAssertEqual(searchEvent.parameters["query_length"], .integer(12))
        XCTAssertNil(searchEvent.parameters["keyword"])
        XCTAssertEqual(
            TK8AnalyticsEvent.characterSelected(characterID: "jin").name,
            "character_selected"
        )

        let screenEvent = TK8AnalyticsEvent.screenViewed(.memoICloudSettings)
        XCTAssertEqual(screenEvent.parameters["firebase_screen"], .string("memo_icloud_settings"))

        let upsell = TK8AnalyticsEvent.memoICloudUpsellTapped(source: .memoMenu)
        XCTAssertEqual(upsell.name, "memo_icloud_upsell_tapped")
        XCTAssertEqual(upsell.parameters, ["entry_source": .string("memo_menu")])

        let toggled = TK8AnalyticsEvent.memoICloudSyncToggled(enabled: false)
        XCTAssertEqual(toggled.name, "memo_icloud_sync_toggled")
        XCTAssertEqual(toggled.parameters, ["enabled": .boolean(false)])

        let failed = TK8AnalyticsEvent.memoICloudSyncFailed(failureCode: .quotaExceeded)
        XCTAssertEqual(failed.name, "memo_icloud_sync_failed")
        XCTAssertEqual(failed.parameters, ["failure_code": .string("quota_exceeded")])

        let recoveryScreen = TK8AnalyticsEvent.screenViewed(.memoRecoverySnapshots)
        XCTAssertEqual(recoveryScreen.parameters["firebase_screen"], .string("memo_recovery_snapshots"))

        let restoredSingle = TK8AnalyticsEvent.memoSnapshotRestored(scope: .single)
        XCTAssertEqual(restoredSingle.name, "memo_snapshot_restored")
        XCTAssertEqual(restoredSingle.parameters, ["restore_scope": .string("single")])

        let restoredAll = TK8AnalyticsEvent.memoSnapshotRestored(scope: .all)
        XCTAssertEqual(restoredAll.name, "memo_snapshot_restored")
        XCTAssertEqual(restoredAll.parameters, ["restore_scope": .string("all")])
    }

    func test_memoSaveDecisionDistinguishesCreateUpdateAndSkippedChanges() {
        let memo = Memo(
            id: UUID(),
            characterName: "common",
            title: "Title",
            body: "Title\nBody",
            isPinned: false,
            updatedAt: Date()
        )

        XCTAssertEqual(
            memoSaveDecision(
                memo: nil,
                selectedCharacterName: "common",
                title: "",
                body: "\n",
                isPinned: false
            ),
            .emptyContent
        )
        XCTAssertEqual(
            memoSaveDecision(
                memo: nil,
                selectedCharacterName: "common",
                title: " \t\n",
                body: "\n",
                isPinned: false
            ),
            .emptyContent
        )
        XCTAssertEqual(
            memoSaveDecision(
                memo: nil,
                selectedCharacterName: "common",
                title: "",
                body: " \n\n\t\n",
                isPinned: false
            ),
            .emptyContent
        )
        XCTAssertEqual(
            memoSaveDecision(
                memo: nil,
                selectedCharacterName: "common",
                title: "Title",
                body: "\n\n\n",
                isPinned: false
            ),
            .create
        )
        XCTAssertEqual(
            memoSaveDecision(
                memo: nil,
                selectedCharacterName: "common",
                title: "Title",
                body: "Title\nBody",
                isPinned: false
            ),
            .create
        )
        XCTAssertEqual(
            memoSaveDecision(
                memo: memo,
                selectedCharacterName: "common",
                title: "Title",
                body: "Title\nBody",
                isPinned: false
            ),
            .unchanged
        )
        XCTAssertEqual(
            memoSaveDecision(
                memo: memo,
                selectedCharacterName: "common",
                title: "Title",
                body: "Title\nChanged",
                isPinned: false
            ),
            .update
        )
    }
}

@MainActor
private final class ManualAnalyticsScheduler: AnalyticsScheduler {
    private var tasks: [ManualAnalyticsTask] = []

    @discardableResult
    func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> AnalyticsScheduledTask {
        let task = ManualAnalyticsTask(action: action)
        tasks.append(task)
        return task
    }

    func runPending() {
        let pendingTasks = tasks
        tasks.removeAll()
        pendingTasks.forEach { $0.runIfNeeded() }
    }
}

@MainActor
private final class ManualAnalyticsTask: AnalyticsScheduledTask {
    private let action: () -> Void
    private var isCancelled = false

    init(action: @escaping () -> Void) {
        self.action = action
    }

    func cancel() {
        isCancelled = true
    }

    func runIfNeeded() {
        guard !isCancelled else { return }
        action()
    }
}

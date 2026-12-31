//
//  MemoComposeTests.swift
//  TK8Tests
//

@testable import TK8
import XCTest
import Combine
import UIKit

final class MemoComposeTests: XCTestCase {
    func test_newMemoAutomaticallyFocusesOnlyOnFirstAppearance() {
        var sut = MemoAutoFocusPolicy(startsEditing: true)

        XCTAssertTrue(sut.shouldFocusOnAppearance())
        XCTAssertFalse(sut.shouldFocusOnAppearance())
    }

    func test_existingMemoNeverAutomaticallyFocuses() {
        var sut = MemoAutoFocusPolicy(startsEditing: false)

        XCTAssertFalse(sut.shouldFocusOnAppearance())
        XCTAssertFalse(sut.shouldFocusOnAppearance())
    }
}

extension MemoComposeTests {
    @MainActor
    func test_doneShowsSavedMemoInReadingModeAndKeepsMarkdownSource() throws {
        let repository = MockMemoRepository()
        let sut = makeController(repository: repository)
        sut.loadViewIfNeeded()
        sut.setupNavigationBar()
        let screen = sut.view as! MemoComposeView

        XCTAssertTrue(screen.bodyField.isEditable)
        screen.titleField.text = "# Matchup"
        screen.bodyField.text = "## Punishes\n- jab\n"

        tapPrimaryButton(in: sut)

        XCTAssertFalse(screen.bodyField.isEditable)
        XCTAssertEqual(screen.titleField.text, "# Matchup")
        XCTAssertEqual(repository.memos.map(\.body), ["# Matchup\n## Punishes\n- jab\n"])
        let readingScrollView = try XCTUnwrap(screen.subviews.first { $0 is UIScrollView && !$0.isHidden })
        XCTAssertEqual(readingScrollView.subviews.compactMap { $0 as? UITextView }.first?.text, "Punishes\n• jab\n")

        tapPrimaryButton(in: sut)

        XCTAssertTrue(screen.bodyField.isEditable)
        XCTAssertEqual(screen.bodyField.text, "## Punishes\n- jab\n")
    }

    @MainActor
    func test_existingMemoStartsInReadingModeAndUnchangedDoneKeepsOriginalBytes() throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "common", title: "Matchup", body: "Matchup\r\n## Notes\r\n- jab", isPinned: false)
        let sut = makeController(repository: repository, memo: memo)
        sut.loadViewIfNeeded()
        let screen = sut.view as! MemoComposeView

        XCTAssertFalse(screen.bodyField.isEditable)
        tapPrimaryButton(in: sut)
        XCTAssertEqual(screen.bodyField.text, "## Notes\r\n- jab")
        tapPrimaryButton(in: sut)

        XCTAssertFalse(screen.bodyField.isEditable)
        XCTAssertEqual(repository.memos, [memo])
    }

    @MainActor
    func test_failedDoneKeepsEditingAndRetryCreatesOneMemo() {
        let repository = MockMemoRepository()
        repository.saveError = NSError(domain: "MemoComposeTests", code: 1)
        let sut = makeController(repository: repository)
        sut.loadViewIfNeeded()
        let screen = sut.view as! MemoComposeView
        screen.bodyField.text = "## Draft"

        tapPrimaryButton(in: sut)

        XCTAssertTrue(screen.bodyField.isEditable)
        XCTAssertEqual(screen.bodyField.text, "## Draft")
        XCTAssertTrue(repository.memos.isEmpty)

        repository.saveError = nil
        tapPrimaryButton(in: sut)

        XCTAssertFalse(screen.bodyField.isEditable)
        XCTAssertEqual(repository.memos.map(\.body), ["\n## Draft"])
    }

    @MainActor
    func test_clearingAnExistingMemoKeepsDraftAndDoesNotLogASave() throws {
        let repository = MockMemoRepository()
        let analytics = RecordingAnalyticsClient()
        let memo = try repository.save(character: "common", title: "Original", body: "Original\nBody", isPinned: false)
        let sut = makeController(repository: repository, memo: memo, analytics: analytics)
        sut.loadViewIfNeeded()
        let screen = sut.view as! MemoComposeView
        tapPrimaryButton(in: sut)
        screen.titleField.text = ""
        screen.bodyField.text = " "

        tapPrimaryButton(in: sut)

        XCTAssertTrue(screen.bodyField.isEditable)
        XCTAssertEqual(screen.bodyField.text, " ")
        XCTAssertEqual(repository.memos, [memo])
        XCTAssertEqual(analytics.events, [.memoComposeStarted(mode: .edit)])
    }

    @MainActor
    func test_onlyCompletedRemovalAutomaticallySaves() {
        let repository = MockMemoRepository()
        let sut = makeController(repository: repository)
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.pushViewController(sut, animated: false)
        sut.loadViewIfNeeded()
        let screen = sut.view as! MemoComposeView
        screen.bodyField.text = "- pending"

        sut.willMove(toParent: nil)
        sut.didMove(toParent: navigation)

        XCTAssertTrue(repository.memos.isEmpty)
        XCTAssertTrue(screen.bodyField.isEditable)
        XCTAssertEqual(screen.bodyField.text, "- pending")

        XCTAssertTrue(navigation.popViewController(animated: false) === sut)
        XCTAssertEqual(repository.memos.map(\.body), ["\n- pending"])
        sut.didMove(toParent: nil)
        XCTAssertEqual(repository.memos.count, 1)
    }

    @MainActor
    func test_cancellingInteractivePopKeepsEditorAndDoesNotSave() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let repository = MockMemoRepository()
        let sut = makeController(repository: repository)
        let navigation = UINavigationController(rootViewController: UIViewController())
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))

        navigation.pushViewController(sut, animated: false)
        try await Task.sleep(for: .milliseconds(200))
        let screen = sut.view as! MemoComposeView
        screen.bodyField.text = "- pending"
        let transition = MemoTestPopTransition()
        navigation.delegate = transition
        navigation.popViewController(animated: true)
        await fulfillment(of: [transition.started], timeout: 2)
        transition.interaction.update(0.25)
        transition.interaction.cancel()

        await fulfillment(of: [transition.completed], timeout: 3)

        XCTAssertTrue(transition.wasCancelled)
        XCTAssertTrue(navigation.topViewController === sut)
        XCTAssertTrue(screen.bodyField.isEditable)
        XCTAssertEqual(screen.bodyField.text, "- pending")
        XCTAssertTrue(repository.memos.isEmpty)
    }

    @MainActor
    func test_donePersistsCanonicallyEquivalentMarkdownInputVerbatim() throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "common", title: "Title", body: "Title\ncafé", isPinned: false)
        let sut = makeController(repository: repository, memo: memo)
        sut.loadViewIfNeeded()
        tapPrimaryButton(in: sut)
        let body = "cafe\u{301}"
        (sut.view as! MemoComposeView).bodyField.text = body

        tapPrimaryButton(in: sut)

        XCTAssertEqual(Array(repository.memos[0].body.utf8), Array("Title\n\(body)".utf8))
    }

    @MainActor
    func test_pinOnlyEditKeepsRemoteContentAndModificationDate() throws {
        let coreData = InMemoryCoreDataManager()
        let repository = DefaultMemoRepository(coreDataManager: coreData)
        let storage = CoreDataMemoSyncStorage(coreDataManager: coreData)
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let viewModel = MemoComposeViewModel(
            memoViewModel: MemoViewModel(memoRepository: repository),
            memo: original,
            analytics: RecordingAnalyticsClient()
        )
        viewModel.beginEditing()
        var remote = try XCTUnwrap(storage.fetchPayload(id: original.id))
        remote.title = "V2"
        remote.body = "V2\n**New content**"
        remote.characterName = "Reina"
        remote.updatedAt = original.updatedAt.addingTimeInterval(60)
        try storage.upsertRemotePayload(remote)

        XCTAssertEqual(viewModel.applyRemoteRefresh(remote.memo), .ignored)
        XCTAssertTrue(viewModel.togglePin(title: original.title, body: original.rawBody))
        XCTAssertEqual(viewModel.finishEditing(title: original.title, body: original.rawBody), .persisted)

        var expected = remote.memo
        expected.isPinned = true
        XCTAssertEqual(try repository.fetchMemos(), [expected])
        XCTAssertEqual(viewModel.memo, expected)
        XCTAssertEqual(viewModel.characterName, remote.characterName)
    }

    @MainActor
    func test_identicalRemotePinEditSkipsWriteAndKeepsRemoteTimestamp() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let viewModel = MemoComposeViewModel(
            memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
            analytics: RecordingAnalyticsClient()
        )
        viewModel.beginEditing()
        var remote = original
        remote.title = "V2"
        remote.body = "V2\nRemote edit"
        remote.isPinned = true
        remote.updatedAt = original.updatedAt.addingTimeInterval(60)
        repository.memos = [remote]
        repository.updateError = CocoaError(.fileWriteUnknown)
        viewModel.applyRemoteRefresh(remote)
        XCTAssertTrue(viewModel.togglePin(title: original.title, body: original.rawBody))

        XCTAssertEqual(viewModel.finishEditing(title: original.title, body: original.rawBody), .skipped)
        XCTAssertEqual(viewModel.memo, remote)
        XCTAssertEqual(repository.memos, [remote])
        XCTAssertEqual(repository.updateCallCount, 0)
    }

    @MainActor
    func test_restoredDraftMergesBodyAndRetainsOriginalBaselineAcrossAutosaveFailures() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let drafts = MemoDraftStore()
        let memoViewModel = MemoViewModel(memoRepository: repository)
        let analytics = RecordingAnalyticsClient()
        let draft = MemoDraft(id: original.id, memo: original, title: original.title, rawBody: "Draft body",
                              characterName: original.characterName, isPinned: original.isPinned)
        drafts.retain(draft)

        var remote = original
        remote.title = "V2"
        remote.body = "V2\nOriginal"
        remote.isPinned = true
        remote.updatedAt += 60
        repository.memos = [remote]

        var editor = MemoComposeViewModel(memoViewModel: memoViewModel, memo: remote, analytics: analytics,
                                          draft: draft, draftStore: drafts)
        repository.updateError = CocoaError(.fileWriteUnknown)
        repository.fetchError = CocoaError(.fileReadUnknown)
        for _ in 0..<2 {
            XCTAssertEqual(editor.autosave(title: draft.title, body: draft.rawBody), draft.id)
            let retained = try XCTUnwrap(drafts.drafts.first)
            XCTAssertEqual(retained.memo, original)
            editor = MemoComposeViewModel(memoViewModel: memoViewModel, memo: remote, analytics: analytics,
                                          draft: retained, draftStore: drafts)
        }

        repository.updateError = nil
        XCTAssertEqual(editor.finishEditing(title: draft.title, body: draft.rawBody), .persisted)
        let saved = try XCTUnwrap(repository.memos.first)
        XCTAssertEqual(saved.id, original.id)
        XCTAssertEqual(saved.title, remote.title)
        XCTAssertEqual(saved.rawBody, draft.rawBody)
        XCTAssertTrue(saved.isPinned)
        XCTAssertTrue(drafts.drafts.isEmpty)
    }

    @MainActor
    func test_doneMergesLatestStoredTitleBeforeRemoteRefreshArrives() throws {
        let coreData = InMemoryCoreDataManager()
        let repository = DefaultMemoRepository(coreDataManager: coreData)
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        var remote = original
        remote.title = "V2"
        remote.body = "V2\nOriginal"
        _ = try XCTUnwrap(repository.update(memo: remote))

        XCTAssertEqual(editor.finishEditing(title: original.title, body: "Edited body"), .persisted)
        let saved = try XCTUnwrap(repository.fetchMemos().first)
        XCTAssertEqual(saved.title, "V2")
        XCTAssertEqual(saved.rawBody, "Edited body")
    }

    @MainActor
    func test_unchangedDoneAdoptsLatestStoredMemoWithoutWriting() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        editor.applyRemoteRefresh(nil)
        var remote = original
        remote.isPinned = true
        repository.memos = [remote]

        XCTAssertEqual(editor.finishEditing(title: original.title, body: original.rawBody), .skipped)
        XCTAssertEqual(editor.memo, remote)
        XCTAssertEqual(repository.updateCallCount, 0)
    }

    @MainActor
    func test_editedDoneRecreatesMemoDeletedBeforeRemoteRefresh() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "Note", body: "Note\nOriginal", isPinned: true)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        try repository.delete(memo: original)

        XCTAssertEqual(editor.finishEditing(title: original.title, body: "Edited body"), .persisted)
        XCTAssertEqual(repository.memos.count, 1)
        let recreated = try XCTUnwrap(repository.memos.first)
        XCTAssertNotEqual(recreated.id, original.id)
        XCTAssertEqual(recreated.title, original.title)
        XCTAssertEqual(recreated.rawBody, "Edited body")
        XCTAssertEqual(recreated.characterName, original.characterName)
        XCTAssertEqual(recreated.isPinned, original.isPinned)
        XCTAssertEqual(editor.memo, recreated)
    }

    @MainActor
    func test_unchangedDoneDetectsDeletionBeforeRemoteRefreshWithoutWriting() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "Note", body: "Note\nOriginal", isPinned: false)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        try repository.delete(memo: original)

        XCTAssertEqual(editor.finishEditing(title: original.title, body: original.rawBody), .deletedRemotely)
        XCTAssertFalse(editor.isEditing)
        XCTAssertEqual(repository.updateCallCount, 0)
        XCTAssertTrue(repository.memos.isEmpty)
    }

    @MainActor
    func test_doneIgnoresStaleRemoteRefreshAfterStorageRevertsToBaseline() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        var remote = original
        remote.title = "V2"
        remote.body = "V2\nOriginal"
        repository.memos = [remote]
        editor.applyRemoteRefresh(remote)
        repository.memos = [original]

        XCTAssertEqual(editor.finishEditing(title: original.title, body: "Edited body"), .persisted)
        let saved = try XCTUnwrap(repository.memos.first)
        XCTAssertEqual(saved.title, "V1")
        XCTAssertEqual(saved.rawBody, "Edited body")
    }

    @MainActor
    func test_failedLatestLookupKeepsLastObservedRemoteMemo() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "V1", body: "V1\nOriginal", isPinned: false)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        var remote = original
        remote.title = "V2"
        remote.body = "V2\nOriginal"
        repository.memos = [remote]
        editor.applyRemoteRefresh(remote)
        repository.fetchError = CocoaError(.fileReadUnknown)

        XCTAssertEqual(editor.finishEditing(title: original.title, body: "Edited body"), .persisted)
        let saved = try XCTUnwrap(repository.memos.first)
        XCTAssertEqual(saved.title, "V2")
        XCTAssertEqual(saved.rawBody, "Edited body")
    }

    @MainActor
    func test_pinOnlyDonePreservesRemoteEmptyContent() throws {
        let repository = MockMemoRepository()
        let original = try repository.save(character: "Jin", title: "Note", body: "Note\nOriginal", isPinned: false)
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: RecordingAnalyticsClient())
        editor.beginEditing()
        XCTAssertTrue(editor.togglePin(title: original.title, body: original.rawBody))
        var remote = original
        remote.title = ""
        remote.body = "\n"
        repository.memos = [remote]

        XCTAssertEqual(editor.finishEditing(title: original.title, body: original.rawBody), .persisted)
        let saved = try XCTUnwrap(repository.memos.first)
        XCTAssertTrue(saved.isPinned)
        XCTAssertEqual(saved.title, remote.title)
        XCTAssertEqual(saved.body, remote.body)
    }

    @MainActor
    func test_doneWithEmptyMergeKeepsInputsAndShowsAlertWithoutWriting() throws {
        let repository = MockMemoRepository()
        let analytics = RecordingAnalyticsClient()
        let original = try repository.save(character: "Jin", title: "Title", body: "Title\nBody", isPinned: false)
        let controller = makeController(repository: repository, memo: original, analytics: analytics)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let screen = try XCTUnwrap(controller.view as? MemoComposeView)
        tapPrimaryButton(in: controller)
        screen.titleField.text = " "
        var remote = original
        remote.body = "Title\n"
        repository.memos = [remote]

        tapPrimaryButton(in: controller)

        XCTAssertTrue(screen.bodyField.isEditable)
        XCTAssertEqual(screen.titleField.text, " ")
        XCTAssertEqual(screen.bodyField.text, "Body")
        let alert = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "Could not merge changes".localized())
        XCTAssertEqual(alert.message, "Another device cleared the remaining text, leaving the memo empty. Edit the memo before saving.".localized())
        XCTAssertEqual(repository.updateCallCount, 0)
        XCTAssertEqual(repository.memos, [remote])
        XCTAssertFalse(analytics.events.contains(.memoSaveSucceeded(mode: .edit)))
    }

    @MainActor
    func test_autosaveWithEmptyMergeRetainsDraftWithoutWriting() throws {
        let repository = MockMemoRepository()
        let analytics = RecordingAnalyticsClient()
        let original = try repository.save(character: "Jin", title: "Title", body: "Title\nBody", isPinned: false)
        let drafts = MemoDraftStore()
        let editor = MemoComposeViewModel(memoViewModel: MemoViewModel(memoRepository: repository), memo: original,
                                          analytics: analytics, draftStore: drafts)
        editor.beginEditing()
        var remote = original
        remote.body = "Title\n "
        repository.memos = [remote]

        XCTAssertEqual(editor.autosave(title: "", body: original.rawBody), original.id)

        let retained = try XCTUnwrap(drafts.drafts.first)
        XCTAssertEqual(retained.memo, original)
        XCTAssertEqual(retained.title, "")
        XCTAssertEqual(retained.rawBody, "Body")
        XCTAssertEqual(repository.updateCallCount, 0)
        XCTAssertEqual(repository.memos, [remote])
        XCTAssertFalse(analytics.events.contains(.memoSaveSucceeded(mode: .edit)))
    }

    @MainActor
    func test_readingPinRendersMergedContentBeforeEditingAgain() throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Jin", title: "Old", body: "Old\nBody", isPinned: false)
        let controller = makeController(repository: repository, memo: memo)
        let screen = try XCTUnwrap(controller.view as? MemoComposeView)
        repository.memos[0].title = "Remote"
        repository.memos[0].body = "Remote\nNew body"
        let menu = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.last?.menu)
        let pin = try XCTUnwrap(menu.children.compactMap { $0 as? UIAction }.first {
            !$0.attributes.contains(.destructive)
        })
        UIButton().sendAction(pin)
        XCTAssertTrue(repository.memos[0].isPinned)
        XCTAssertEqual(screen.titleContent, "Remote")
        XCTAssertEqual(screen.bodyContent, "New body")
        tapPrimaryButton(in: controller)
        tapPrimaryButton(in: controller)
        XCTAssertEqual(repository.memos[0].title, "Remote")
        XCTAssertEqual(repository.memos[0].rawBody, "New body")
    }

    @MainActor
    func test_delayedRemoteRefreshAfterDoneKeepsSavedContent() async throws {
        let repository = MockMemoRepository()
        let changes = PassthroughSubject<Void, Never>()
        let list = MemoViewModel(memoRepository: repository, remoteChangesPublisher: changes.eraseToAnyPublisher())
        let memo = try repository.save(character: "Jin", title: "Old", body: "Old\nBody", isPinned: false)
        let analytics = RecordingAnalyticsClient()
        let editor = MemoComposeViewModel(memoViewModel: list, memo: memo, analytics: analytics)
        let controller = MemoComposeViewController(
            composeViewModel: editor, characterListViewModel: MemoTestCharacters(), analytics: analytics,
            makeCharacterSelectViewController: { fatalError("Unexpected character selection") }
        )
        let screen = try XCTUnwrap(controller.view as? MemoComposeView)
        tapPrimaryButton(in: controller)
        screen.titleField.text = "Saved"
        changes.send(())
        tapPrimaryButton(in: controller)

        let delivered = expectation(description: "Queued refresh delivered")
        DispatchQueue.main.async { delivered.fulfill() }
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(repository.memos.first?.title, "Saved")
        XCTAssertEqual(editor.memo, repository.memos.first)
        XCTAssertEqual(screen.titleField.text, "Saved")
    }

    @MainActor
    func test_readingRefreshPreservesScrollAndRendersChangedContent() async throws {
        let repository = MockMemoRepository()
        let remoteChanges = PassthroughSubject<Void, Never>()
        let memoViewModel = MemoViewModel(memoRepository: repository, remoteChangesPublisher: remoteChanges.eraseToAnyPublisher())
        let body = Array(repeating: "Long memo line", count: 100).joined(separator: "\n")
        let original = try repository.save(character: "Jin", title: "Original", body: "Original\n" + body, isPinned: false)
        let analytics = RecordingAnalyticsClient()
        let editor = MemoComposeViewModel(memoViewModel: memoViewModel, memo: original, analytics: analytics)
        let controller = MemoComposeViewController(
            composeViewModel: editor, characterListViewModel: MemoTestCharacters(), analytics: analytics,
            makeCharacterSelectViewController: { fatalError("Unexpected character selection") }
        )
        let screen = try XCTUnwrap(controller.view as? MemoComposeView)
        screen.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        screen.layoutIfNeeded()
        let scroll = try XCTUnwrap(screen.subviews.compactMap { $0 as? UIScrollView }.first { !$0.isHidden })
        XCTAssertGreaterThan(scroll.contentSize.height - scroll.bounds.height, 200)
        scroll.contentOffset = CGPoint(x: 0, y: 200)

        func apply(_ memo: Memo) async {
            repository.memos = [memo]
            remoteChanges.send(())
            let rendered = expectation(description: "Reading refresh rendered")
            DispatchQueue.main.async { rendered.fulfill() }
            await fulfillment(of: [rendered], timeout: 2)
        }

        var remote = original
        remote.isPinned = true
        await apply(remote)
        XCTAssertTrue(editor.isPinned)
        XCTAssertEqual(scroll.contentOffset.y, 200, accuracy: 0.5)

        remote.title = "Updated"
        remote.body = "Updated\n" + body.replacingOccurrences(of: "Long memo line", with: "New memo line")
        await apply(remote)
        XCTAssertEqual(scroll.contentOffset.y, 200, accuracy: 0.5)
        XCTAssertEqual(scroll.subviews.compactMap { $0 as? UILabel }.first?.text, "Updated")
        XCTAssertTrue(scroll.subviews.compactMap { $0 as? UITextView }.first?.text.hasPrefix("New memo line") == true)

        remote.body = "Updated\nShort body"
        await apply(remote)
        XCTAssertEqual(scroll.contentOffset.y, 0, accuracy: 0.5)
        XCTAssertEqual(scroll.subviews.compactMap { $0 as? UITextView }.first?.text, "Short body")
    }

    @MainActor
    func test_contentOnlyEditSeedsLegacyPinTimestampFromOldModification() throws {
        let coreData = InMemoryCoreDataManager()
        let repository = DefaultMemoRepository(coreDataManager: coreData)
        let storage = CoreDataMemoSyncStorage(coreDataManager: coreData)
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let original = SyncedMemoPayload(id: UUID(), characterName: "Jin", title: "Note",
                                         body: "Original", isPinned: true, updatedAt: oldDate,
                                         pinUpdatedAt: nil, cloudSystemFields: nil)
        try storage.upsertRemotePayload(original)
        var edited = original.memo
        edited.body = "Edited"
        let updated = try XCTUnwrap(repository.update(memo: edited))
        XCTAssertGreaterThan(updated.updatedAt, oldDate)
        XCTAssertEqual(try storage.fetchPayload(id: original.id)?.pinUpdatedAt, oldDate)
    }

    @MainActor
    func test_doneAfterRemoteDeletionPopsUnchangedEditorWithoutSaving() throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Jin", title: "Note", body: "Note\nUnchanged", isPinned: false)
        let analytics = RecordingAnalyticsClient()
        let viewModel = MemoComposeViewModel(
            memoViewModel: MemoViewModel(memoRepository: repository), memo: memo, analytics: analytics
        )
        let controller = MemoComposeViewController(
            composeViewModel: viewModel, characterListViewModel: MemoTestCharacters(), analytics: analytics,
            makeCharacterSelectViewController: { fatalError("Unexpected character selection") }
        )
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        navigation.pushViewController(controller, animated: false)
        controller.loadViewIfNeeded()
        tapPrimaryButton(in: controller)
        XCTAssertTrue(viewModel.isEditing)
        try repository.delete(memo: memo)
        XCTAssertEqual(viewModel.applyRemoteRefresh(nil), .ignored)

        tapPrimaryButton(in: controller)

        XCTAssertTrue(navigation.topViewController === root)
        XCTAssertFalse(viewModel.isEditing)
        XCTAssertTrue(repository.memos.isEmpty)
    }

    @MainActor
    private func tapPrimaryButton(in controller: UIViewController) {
        guard let button = controller.navigationItem.rightBarButtonItems?.first,
              let action = button.action else {
            return XCTFail("Expected a reading or editing action")
        }
        UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil)
    }

    @MainActor
    private func makeController(
        repository: MockMemoRepository,
        memo: Memo? = nil,
        analytics: RecordingAnalyticsClient = RecordingAnalyticsClient()
    ) -> MemoComposeViewController {
        let viewModel = MemoComposeViewModel(
            memoViewModel: MemoViewModel(memoRepository: repository),
            memo: memo,
            analytics: analytics
        )
        return MemoComposeViewController(
            composeViewModel: viewModel,
            characterListViewModel: MemoTestCharacters(),
            analytics: analytics,
            makeCharacterSelectViewController: { fatalError("Unexpected character selection") }
        )
    }
}

@MainActor
private final class MemoTestCharacters: CharacterSelectable {
    var filteredCharacters: [Character] = []
    var characterImages: [String: UIImage] = [:]
    var filteredCharactersPublisher: AnyPublisher<[Character], Never> { Just([]).eraseToAnyPublisher() }
    var characterImagesPublisher: AnyPublisher<[String: UIImage], Never> { Just([:]).eraseToAnyPublisher() }
    func filter(by keyword: String) {}
    func resetFilter() {}
    func loadImage(for character: Character) {}
    func image(for key: String) -> UIImage? { nil }
}

@MainActor
private final class MemoTestPopTransition: NSObject, UINavigationControllerDelegate, UIViewControllerAnimatedTransitioning {
    let interaction = UIPercentDrivenInteractiveTransition()
    private(set) var wasCancelled = false
    let started = XCTestExpectation(description: "Started interactive navigation transition")
    let completed = XCTestExpectation(description: "Completed interactive navigation transition")

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        operation == .pop ? self : nil
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? {
        interaction
    }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        0.2
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        started.fulfill()
        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to) else {
            context.completeTransition(false)
            completed.fulfill()
            return
        }
        context.containerView.insertSubview(to, belowSubview: from)
        UIView.animate(withDuration: transitionDuration(using: context)) {
            from.alpha = 0
        } completion: { _ in
            from.alpha = 1
            self.wasCancelled = context.transitionWasCancelled
            context.completeTransition(!self.wasCancelled)
            self.completed.fulfill()
        }
    }
}

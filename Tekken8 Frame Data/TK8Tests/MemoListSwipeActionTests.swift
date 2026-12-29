@testable import TK8
import Combine
import UIKit
import XCTest

@MainActor
final class MemoListSwipeActionTests: XCTestCase {
    func test_trailingSwipePresentsDeleteConfirmationWithoutImmediateDelete() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Jin", title: "Heat Smash", body: "Heat Smash\n+9 on block", isPinned: false)
        let (list, navigation, window) = try await makeLoadedList(repository: repository)
        defer { window.isHidden = true }
        _ = navigation

        let config = try XCTUnwrap(list.trailingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        XCTAssertFalse(config.performsFirstActionWithFullSwipe)
        XCTAssertEqual(config.actions.count, 1)
        let action = try XCTUnwrap(config.actions.first)
        XCTAssertEqual(action.style, .destructive)
        XCTAssertEqual(action.title, "Delete".localized())

        var completionResult: Bool?
        action.handler(action, UIView()) { completionResult = $0 }

        XCTAssertEqual(completionResult, false)
        let alert = try await awaitAlert(on: list)
        XCTAssertEqual(alert.title, "Delete Memo".localized())
        XCTAssertEqual(alert.message, "Are you sure you want to delete this memo?".localized())
        XCTAssertEqual(alert.actions.map(\.title), ["Cancel".localized(), "Delete".localized()])
        XCTAssertEqual(alert.actions.map(\.style), [.cancel, .destructive])
        XCTAssertEqual(repository.memos, [memo])

        await dismissAlert(alert)
    }

    func test_confirmSwipeDeleteRemovesMemoAndDraft() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Kazuya", title: "EWGF", body: "EWGF\nPunish -14", isPinned: false)
        let drafts = MemoDraftStore()
        drafts.retain(MemoDraft(
            id: memo.id,
            memo: memo,
            title: memo.title,
            rawBody: "Unsaved edit",
            characterName: memo.characterName,
            isPinned: memo.isPinned
        ))
        let viewModel = MemoViewModel(memoRepository: repository)
        let (list, navigation, window) = try await makeLoadedList(
            repository: repository,
            viewModel: viewModel,
            drafts: drafts
        )
        defer { window.isHidden = true }
        _ = navigation

        list.confirmSwipeDelete(memo)

        XCTAssertTrue(repository.memos.isEmpty)
        XCTAssertTrue(viewModel.memos.isEmpty)
        XCTAssertTrue(drafts.drafts.isEmpty)
    }

    func test_confirmSwipeDeleteRefreshFailureDoesNotReportDeleteFailure() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Paul", title: "Punish", body: "Notes", isPinned: false)
        let viewModel = MemoViewModel(memoRepository: repository)
        let (list, _, window) = try await makeLoadedList(viewModel: viewModel)
        defer { window.isHidden = true }

        repository.fetchError = CocoaError(.fileReadUnknown)
        list.confirmSwipeDelete(memo)

        XCTAssertTrue(repository.memos.isEmpty)
        XCTAssertTrue(viewModel.filteredMemos.isEmpty)
        XCTAssertNil(presentedAlert(from: list))
    }

    func test_pinPreservesLatestStoredContentAndUsesDisplayedAction() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Paul", title: "Old", body: "Notes", isPinned: false)
        let (list, _, window) = try await makeLoadedList(repository: repository)
        defer { window.isHidden = true }

        var latest = memo
        latest.title = "New"
        latest.body = "Updated notes"
        latest.characterName = "Jin"
        latest.updatedAt = memo.updatedAt.addingTimeInterval(60)
        repository.memos = [latest]

        XCTAssertTrue(list.togglePin(for: memo))
        latest.isPinned = true
        XCTAssertEqual(repository.memos, [latest])
        XCTAssertTrue(list.togglePin(for: memo))
        XCTAssertEqual(repository.memos, [latest])
    }

    func test_pinAlreadyAppliedRemotelyRefreshesListWithoutWriting() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Paul", title: "Old", body: "Notes", isPinned: false)
        let viewModel = MemoViewModel(memoRepository: repository)
        let (list, _, window) = try await makeLoadedList(viewModel: viewModel)
        defer { window.isHidden = true }

        var remote = memo
        remote.isPinned = true
        remote.title = "Remote"
        repository.memos = [remote]

        XCTAssertTrue(list.togglePin(for: memo))
        XCTAssertEqual(repository.updateCallCount, 0)
        XCTAssertEqual(viewModel.filteredMemos, [remote])
    }

    func test_pinSkipsWriteWhenLatestMemoIsMissingOrUnreadable() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Paul", title: "Old", body: "Notes", isPinned: false)
        let (list, _, window) = try await makeLoadedList(repository: repository)
        defer { window.isHidden = true }

        repository.memos = []
        XCTAssertFalse(list.togglePin(for: memo))
        repository.memos = [memo]
        repository.fetchError = CocoaError(.fileReadUnknown)
        XCTAssertFalse(list.togglePin(for: memo))
        XCTAssertEqual(repository.updateCallCount, 0)
        let alert = try await awaitAlert(on: list)
        await dismissAlert(alert)
    }

    func test_confirmSwipeDeleteFailureShowsErrorAlert() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Paul", title: "Deathfist", body: "Deathfist\n-17", isPinned: false)
        let (list, navigation, window) = try await makeLoadedList(repository: repository)
        defer { window.isHidden = true }
        _ = navigation

        repository.deleteError = CocoaError(.fileWriteOutOfSpace)
        list.confirmSwipeDelete(memo)

        let alert = try await awaitAlert(on: list)
        XCTAssertEqual(alert.title, "Delete Failed".localized())
        XCTAssertEqual(alert.message, "Unable to delete memo.".localized())
        XCTAssertEqual(repository.memos, [memo])

        await dismissAlert(alert)
    }

    func test_leadingSwipeTogglesPinAndUnpinPreservingUpdatedAt() async throws {
        let coreData = InMemoryCoreDataManager()
        let repository = DefaultMemoRepository(coreDataManager: coreData)
        let saved = try repository.save(character: "Nina", title: "Punish", body: "Punish\nNotes", isPinned: false)
        let originalUpdatedAt = saved.updatedAt
        let viewModel = MemoViewModel(memoRepository: repository)
        let (list, navigation, window) = try await makeLoadedList(viewModel: viewModel)
        defer { window.isHidden = true }
        _ = navigation

        let collectionView = try XCTUnwrap((list.view as? MemoListView)?.collectionView)
        XCTAssertEqual(collectionView.numberOfSections, 1)

        let pinConfig = try XCTUnwrap(list.leadingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        XCTAssertTrue(pinConfig.performsFirstActionWithFullSwipe)
        let pinAction = try XCTUnwrap(pinConfig.actions.first)
        XCTAssertEqual(pinAction.style, .normal)
        XCTAssertEqual(pinAction.title, "Pin".localized())

        var pinCompleted: Bool?
        pinAction.handler(pinAction, UIView()) { pinCompleted = $0 }

        XCTAssertEqual(pinCompleted, true)
        let pinnedMemo = try XCTUnwrap(repository.fetchMemos().first)
        XCTAssertTrue(pinnedMemo.isPinned)
        XCTAssertEqual(pinnedMemo.updatedAt, originalUpdatedAt)
        XCTAssertEqual(collectionView.numberOfSections, 2)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 1)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 0)

        let unpinConfig = try XCTUnwrap(list.leadingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        let unpinAction = try XCTUnwrap(unpinConfig.actions.first)
        XCTAssertEqual(unpinAction.title, "Unpin".localized())

        var unpinCompleted: Bool?
        unpinAction.handler(unpinAction, UIView()) { unpinCompleted = $0 }

        XCTAssertEqual(unpinCompleted, true)
        let unpinnedMemo = try XCTUnwrap(repository.fetchMemos().first)
        XCTAssertFalse(unpinnedMemo.isPinned)
        XCTAssertEqual(unpinnedMemo.updatedAt, originalUpdatedAt)
        XCTAssertEqual(collectionView.numberOfSections, 1)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 1)
    }

    func test_leadingSwipePinFailureShowsErrorAlertAndReportsFalse() async throws {
        let repository = MockMemoRepository()
        let memo = try repository.save(character: "Steve", title: "B1", body: "B1\nCH launch", isPinned: false)
        let (list, navigation, window) = try await makeLoadedList(repository: repository)
        defer { window.isHidden = true }
        _ = navigation

        repository.updateError = CocoaError(.fileWriteOutOfSpace)
        let config = try XCTUnwrap(list.leadingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        let action = try XCTUnwrap(config.actions.first)

        var completed: Bool?
        action.handler(action, UIView()) { completed = $0 }

        XCTAssertEqual(completed, false)
        XCTAssertEqual(repository.memos.first?.isPinned, false)
        let alert = try await awaitAlert(on: list)
        XCTAssertEqual(alert.title, "Could not save memo".localized())
        XCTAssertEqual(alert.message, "Unable to update memo.".localized())

        await dismissAlert(alert)
    }

    func test_swipeActionsDisabledDuringEditingMode() async throws {
        let repository = MockMemoRepository()
        _ = try repository.save(character: "Bryan", title: "3+4", body: "3+4\nKeepout", isPinned: false)
        let (list, navigation, window) = try await makeLoadedList(repository: repository)
        defer { window.isHidden = true }
        _ = navigation

        list.toggleEditingMode()
        XCTAssertTrue(list.isEditing)
        XCTAssertNil(list.leadingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        XCTAssertNil(list.trailingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))

        list.toggleEditingMode()
        XCTAssertFalse(list.isEditing)
        XCTAssertNotNil(list.leadingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        XCTAssertNotNil(list.trailingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
    }

    func test_swipeActionsWorkWhileSearchFilterIsActive() async throws {
        let repository = MockMemoRepository()
        let kazuya = try repository.save(character: "Kazuya", title: "Kazuya Notes", body: "Kazuya Notes\nWavu", isPinned: false)
        let jin = try repository.save(character: "Jin", title: "Jin Notes", body: "Jin Notes\nd2", isPinned: false)
        let viewModel = MemoViewModel(memoRepository: repository)
        let (list, navigation, window) = try await makeLoadedList(repository: repository, viewModel: viewModel)
        defer { window.isHidden = true }
        _ = navigation

        let search = try XCTUnwrap(list.navigationItem.searchController)
        search.isActive = true
        try await awaitCondition("Expected search controller to finish appearing") {
            search.viewIfLoaded?.window != nil && search.transitionCoordinator == nil && !search.isBeingPresented
        }
        search.searchBar.text = "Kazuya"
        list.updateSearchResults(for: search)
        XCTAssertEqual(viewModel.filteredMemos.map(\.id), [kazuya.id])

        let pinConfig = try XCTUnwrap(list.leadingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        let pinAction = try XCTUnwrap(pinConfig.actions.first)
        var pinCompleted: Bool?
        pinAction.handler(pinAction, UIView()) { pinCompleted = $0 }

        XCTAssertEqual(pinCompleted, true)
        XCTAssertEqual(viewModel.filteredMemos.map(\.id), [kazuya.id])
        XCTAssertEqual(viewModel.filteredMemos.first?.isPinned, true)

        let deleteConfig = try XCTUnwrap(list.trailingSwipeActionsConfiguration(for: IndexPath(item: 0, section: 0)))
        let deleteAction = try XCTUnwrap(deleteConfig.actions.first)
        deleteAction.handler(deleteAction, UIView()) { _ in }

        let alert = try await awaitAlert(on: list)
        XCTAssertEqual(alert.title, "Delete Memo".localized())
        await dismissAlert(alert)

        list.confirmSwipeDelete(kazuya)
        XCTAssertEqual(repository.memos.map(\.id), [jin.id])
        XCTAssertTrue(viewModel.filteredMemos.isEmpty)
    }

    // MARK: - Helpers

    private func makeLoadedList(
        repository: MockMemoRepository,
        viewModel: MemoViewModel? = nil,
        drafts: MemoDraftStore? = nil
    ) async throws -> (MemoListViewController, UINavigationController, UIWindow) {
        let resolvedViewModel = viewModel ?? MemoViewModel(memoRepository: repository)
        return try await makeLoadedList(viewModel: resolvedViewModel, drafts: drafts)
    }

    private func makeLoadedList(
        viewModel: MemoViewModel,
        drafts: MemoDraftStore? = nil
    ) async throws -> (MemoListViewController, UINavigationController, UIWindow) {
        let resolvedDrafts = drafts ?? MemoDraftStore()
        let characters = SwipeActionTestCharacters()
        let analytics = RecordingAnalyticsClient()
        let list = MemoListViewController(
            viewModel: viewModel,
            characterListViewModel: characters,
            analytics: analytics,
            draftStore: resolvedDrafts
        ) { memo, draft in
            MemoComposeViewController(
                composeViewModel: MemoComposeViewModel(
                    memoViewModel: viewModel,
                    memo: memo,
                    analytics: analytics,
                    draft: draft,
                    draftStore: resolvedDrafts
                ),
                characterListViewModel: characters,
                analytics: analytics,
                makeCharacterSelectViewController: { fatalError("Unexpected character selection") }
            )
        }
        let navigation = UINavigationController(rootViewController: list)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        try await awaitCondition("Expected memo list to finish appearing") {
            list.viewIfLoaded?.window != nil && list.transitionCoordinator == nil
        }
        return (list, navigation, window)
    }

    private func awaitCondition(_ message: String, condition: () -> Bool) async throws {
        for _ in 0..<50 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTFail(message)
    }

    private func awaitAlert(on list: MemoListViewController) async throws -> UIAlertController {
        for _ in 0..<50 {
            if presentedAlert(from: list)?.isBeingPresented == false {
                return try XCTUnwrap(presentedAlert(from: list))
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        let search = list.navigationItem.searchController
        let diagnostics = [
            "list.presented=\(String(describing: list.presentedViewController))",
            "nav.presented=\(String(describing: list.navigationController?.presentedViewController))",
            "search.presenting=\(String(describing: search?.presentingViewController))",
            "search.presented=\(String(describing: search?.presentedViewController))",
            "search.isBeingPresented=\(String(describing: search?.isBeingPresented))"
        ].joined(separator: ", ")
        XCTFail("Expected alert to appear (\(diagnostics))")
        return try XCTUnwrap(presentedAlert(from: list))
    }

    private func presentedAlert(from list: MemoListViewController) -> UIAlertController? {
        let roots: [UIViewController?] = [
            list,
            list.navigationController,
            list.navigationItem.searchController
        ]
        for root in roots.compactMap({ $0 }) {
            var current: UIViewController? = root
            var visited = Set<ObjectIdentifier>()
            while let controller = current, visited.insert(ObjectIdentifier(controller)).inserted {
                if let alert = controller as? UIAlertController {
                    return alert
                }
                current = controller.presentedViewController
            }
        }
        return nil
    }

    private func dismissAlert(_ alert: UIAlertController) async {
        await withCheckedContinuation { continuation in
            alert.dismiss(animated: false) { continuation.resume() }
        }
    }
}

@MainActor
private final class SwipeActionTestCharacters: CharacterSelectable {
    var filteredCharacters: [Character] = []
    var characterImages: [String: UIImage] = [:]
    var filteredCharactersPublisher: AnyPublisher<[Character], Never> { Just([]).eraseToAnyPublisher() }
    var characterImagesPublisher: AnyPublisher<[String: UIImage], Never> { Just([:]).eraseToAnyPublisher() }
    func filter(by keyword: String) {}
    func resetFilter() {}
    func loadImage(for character: Character) {}
    func image(for key: String) -> UIImage? { nil }
}

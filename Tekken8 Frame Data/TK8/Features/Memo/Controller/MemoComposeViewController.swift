import Combine
import UIKit

final class MemoComposeViewController: BaseViewController {
    private let memoComposeView = MemoComposeView()
    private let composeViewModel: MemoComposeViewModel
    private let characterListViewModel: any CharacterSelectable
    private let makeCharacterSelectViewController: () -> CharacterSelectViewController
    private let analytics: AnalyticsClient
    private var autoFocusPolicy: MemoAutoFocusPolicy
    private var hasHandledDismissSave = false
    private var hasBeenPushed = false
    var onAutosaveFailure: ((UUID) -> Void)?

    init(
        composeViewModel: MemoComposeViewModel,
        characterListViewModel: any CharacterSelectable,
        analytics: AnalyticsClient,
        makeCharacterSelectViewController: @escaping () -> CharacterSelectViewController
    ) {
        self.composeViewModel = composeViewModel
        self.characterListViewModel = characterListViewModel
        self.analytics = analytics
        autoFocusPolicy = MemoAutoFocusPolicy(startsEditing: composeViewModel.isEditing)
        self.makeCharacterSelectViewController = makeCharacterSelectViewController
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = memoComposeView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        memoComposeView.configure(memo: composeViewModel.memo)
        if let draft = composeViewModel.restoredDraft {
            memoComposeView.titleField.text = draft.title
            memoComposeView.bodyField.text = draft.rawBody
        }
        updateCharacter()
        memoComposeView.onCharacterChipTapped = { [weak self] in
            self?.openCharacterSelector()
        }
        updateMode()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        analytics.log(.screenViewed(.memoCompose))
        if autoFocusPolicy.shouldFocusOnAppearance() {
            memoComposeView.focusBody()
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent is UINavigationController {
            hasBeenPushed = true
        } else if parent == nil, hasBeenPushed {
            saveAfterPop()
        }
    }

    override func bindViewModel() {
        composeViewModel.remoteRefreshPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleRemoteRefresh()
            }
            .store(in: &subscriptionSet)
    }

    override func setupNavigationBar() {
        super.setupNavigationBar()
        composeRightBarButtons()
    }

    override func setupDelegation() {
        super.setupDelegation()
        memoComposeView.setTextViewDelegate(self)
    }

    private func openCharacterSelector() {
        guard composeViewModel.isEditing else { return }
        let controller = makeCharacterSelectViewController()
        controller.delegate = self
        navigationController?.pushViewController(controller, animated: true)
    }

    @objc private func editButtonTapped() {
        composeViewModel.beginEditing()
        updateMode()
        memoComposeView.focusBody()
    }

    @objc private func doneButtonTapped() {
        let result = composeViewModel.finishEditing(title: memoComposeView.titleContent, body: memoComposeView.bodyContent)
        if result == .failed {
            showSaveError()
        } else if result == .empty {
            showAlert(title: "Enter a memo title or body".localized())
        } else if result == .emptyAfterMerge {
            showAlert(
                title: "Could not merge changes".localized(),
                message: "Another device cleared the remaining text, leaving the memo empty. Edit the memo before saving.".localized()
            )
        } else if result == .deletedRemotely {
            view.endEditing(true)
            hasHandledDismissSave = true
            if navigationController?.topViewController === self {
                navigationController?.popViewController(animated: true)
            }
        } else {
            view.endEditing(true)
            memoComposeView.configure(memo: composeViewModel.memo)
            updateCharacter()
            updateMode()
        }
    }

    private func saveAfterPop() {
        guard composeViewModel.isEditing, !hasHandledDismissSave else { return }
        hasHandledDismissSave = true
        if let draftID = composeViewModel.autosave(title: memoComposeView.titleContent, body: memoComposeView.bodyContent) {
            onAutosaveFailure?(draftID)
        }
    }

    private func showSaveError() {
        showAlert(title: "Could not save memo".localized())
    }

    private func showAlert(title: String, message: String? = nil) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Close".localized(), style: .cancel))
        present(alert, animated: true)
    }

    private func handleRemoteRefresh() {
        switch composeViewModel.refreshFromStorage() {
        case .ignored:
            break
        case .updatedReadingView:
            refreshReadingView()
        case .deletedWhileReading:
            hasHandledDismissSave = true
            if navigationController?.topViewController === self {
                navigationController?.popViewController(animated: true)
            }
        }
    }

    private func refreshReadingView() {
        memoComposeView.configure(memo: composeViewModel.memo)
        updateCharacter()
        updateMode(resetReadingScrollOffset: false)
    }

    private func updateMode(resetReadingScrollOffset: Bool = true) {
        memoComposeView.setEditing(composeViewModel.isEditing, resetReadingScrollOffset: resetReadingScrollOffset)
        composeRightBarButtons()
    }

    private func updateCharacter() {
        let name = composeViewModel.characterName
        memoComposeView.updateCharacter(name: name, image: characterListViewModel.image(for: name))
    }

    private func composeRightBarButtons() {
        let primaryAction = UIBarButtonItem(
            barButtonSystemItem: composeViewModel.isEditing ? .done : .edit,
            target: self,
            action: composeViewModel.isEditing ? #selector(doneButtonTapped) : #selector(editButtonTapped)
        )
        let hasContent = !memoComposeView.bodyContent.isEmpty || !memoComposeView.titleContent.isEmpty
        navigationItem.rightBarButtonItems = composeViewModel.memo != nil || hasContent
            ? [primaryAction, makeEllipsisButton()]
            : [primaryAction]
    }

    private func makeEllipsisButton() -> UIBarButtonItem {
        let menu = MemoMenuFactory.menu(isPinned: composeViewModel.isPinned) { [weak self] in
            guard let self else { return }
            do {
                try composeViewModel.delete()
                hasHandledDismissSave = true
                navigationController?.popViewController(animated: true)
            } catch {
                return
            }
        } togglePin: { [weak self] in
            guard let self else { return }
            if !composeViewModel.togglePin(title: memoComposeView.titleContent, body: memoComposeView.bodyContent) {
                showSaveError()
            } else if !composeViewModel.isEditing {
                refreshReadingView()
                return
            }
            composeRightBarButtons()
        }
        return UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
    }
}

struct MemoAutoFocusPolicy {
    private let startsEditing: Bool
    private var hasAppeared = false

    init(startsEditing: Bool) {
        self.startsEditing = startsEditing
    }

    mutating func shouldFocusOnAppearance() -> Bool {
        defer { hasAppeared = true }
        return startsEditing && !hasAppeared
    }
}

extension MemoComposeViewController: Selectable {
    func didSelectCharacter(_ character: Character) {
        composeViewModel.characterName = character.nameEN
        updateCharacter()
    }
}

extension MemoComposeViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        memoComposeView.updatePlaceholders()
        memoComposeView.scrollCaretToVisible(in: textView)
        composeRightBarButtons()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        memoComposeView.scrollCaretToVisible(in: textView)
    }

    func textView(_ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String) -> Bool {
        if textView === memoComposeView.titleField, text == "\n" {
            memoComposeView.focusBody()
            return false
        }
        return true
    }
}

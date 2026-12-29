//
//  MemoListViewController.swift
//  TK8
//

import Combine
import UIKit
import UniformTypeIdentifiers

final class MemoListViewController: BaseViewController {
    private typealias Snapshot = NSDiffableDataSourceSnapshot<MemoSection, Memo>
    private typealias memoDataSource = UICollectionViewDiffableDataSource<MemoSection, Memo>
    private typealias MemoComposeFactory = (Memo?, MemoDraft?) -> MemoComposeViewController

    private let memoListView: MemoListView
    private let searchController: UISearchController
    private let memoViewModel: MemoViewModel
    private var dataSource: memoDataSource?
    private let characterListViewModel: any CharacterSelectable
    private var importConfirmationURL: URL?
    private let analytics: AnalyticsClient
    private let searchAnalyticsTracker: SearchAnalyticsTracker
    private var hasLoadedMemos = false
    private let draftStore: MemoDraftStore
    private var pendingAutosaveFailure: UUID?
    private var animateNextSnapshot = false
    private let memoCloudSync: (any MemoCloudSyncing)?
    private let purchases: (any AdRemovalPurchasing)?
    var onOpenICloudSyncSettings: (() -> Void)?
    var onOpenUpgrade: (() -> Void)?

    private let makeMemoComposeViewController: MemoComposeFactory

    init(
        viewModel: MemoViewModel,
        characterListViewModel: any CharacterSelectable,
        analytics: AnalyticsClient,
        draftStore: MemoDraftStore,
        memoCloudSync: (any MemoCloudSyncing)? = nil,
        purchases: (any AdRemovalPurchasing)? = nil,
        onOpenICloudSyncSettings: (() -> Void)? = nil,
        onOpenUpgrade: (() -> Void)? = nil,
        makeMemoComposeViewController: @escaping (Memo?, MemoDraft?) -> MemoComposeViewController
    ) {
        self.memoListView = MemoListView()
        searchController = UISearchController(searchResultsController: nil)
        memoViewModel = viewModel
        self.characterListViewModel = characterListViewModel
        self.analytics = analytics
        self.draftStore = draftStore
        self.memoCloudSync = memoCloudSync
        self.purchases = purchases
        self.onOpenICloudSyncSettings = onOpenICloudSyncSettings
        self.onOpenUpgrade = onOpenUpgrade
        searchAnalyticsTracker = SearchAnalyticsTracker(
            scope: .memoList,
            analytics: analytics
        )
        self.makeMemoComposeViewController = makeMemoComposeViewController
        super.init(nibName: nil, bundle: nil)
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        super.loadView()

        view = memoListView
        do {
            try memoViewModel.fetch()
            hasLoadedMemos = true
        } catch {
            // TODO: 패치 실패를 알림
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        analytics.log(.screenViewed(.memoList))
        composeRightBarButtons()
        presentAutosaveFailureIfPossible()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        searchAnalyticsTracker.cancel()
    }

    override func bindViewModel() {
        memoViewModel.$filteredMemos
            .sink { [weak self] memos in
                self?.updateSnapshot(for: memos)
            }
            .store(in: &subscriptionSet)
        memoCloudSync?.syncStatePublisher
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.composeRightBarButtons() }
            }
            .store(in: &subscriptionSet)
        purchases?.statePublisher
            .map(\.entitlement)
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.composeRightBarButtons() }
            }
            .store(in: &subscriptionSet)
    }

    override func setupDataSource() {
        super.setupDataSource()
        setupDiffableDataSourece()
    }

    override func setupDelegation() {
        super.setupDelegation()
        searchController.delegate = self
        memoListView.collecionViewDelegate(self)
        memoListView.leadingSwipeActionsProvider = { [weak self] indexPath in
            self?.leadingSwipeActionsConfiguration(for: indexPath)
        }
        memoListView.trailingSwipeActionsProvider = { [weak self] indexPath in
            self?.trailingSwipeActionsConfiguration(for: indexPath)
        }
    }

    override func setupNavigationBar() {
        super.setupNavigationBar()
        setupSearchController()
        composeRightBarButtons()
    }

    @objc private func composeButtonTapped() {
        openEditor(memo: nil)
    }

    private func openEditor(memo: Memo?, draft: MemoDraft? = nil) {
        guard let navigationController, navigationController.topViewController === self else { return }
        if memo == nil || draft != nil {
            analytics.log(.memoComposeStarted(mode: memo == nil ? .create : .edit))
        }
        let controller = makeMemoComposeViewController(memo, draft)
        controller.onAutosaveFailure = { [weak self] id in
            self?.pendingAutosaveFailure = id
            DispatchQueue.main.async { [weak self] in
                self?.presentAutosaveFailureIfPossible()
            }
        }
        navigationController.pushViewController(controller, animated: true)
    }

    func reopenDraft(id: UUID) {
        guard let draft = draftStore.drafts.first(where: { $0.id == id }) else { return }
        let memo = memoViewModel.memos.first { $0.id == draft.memo?.id }
        openEditor(memo: memo ?? draft.memo, draft: draft)
    }

    private func presentAutosaveFailureIfPossible() {
        guard let id = pendingAutosaveFailure,
              navigationController?.topViewController === self,
              viewIfLoaded?.window != nil else { return }
        guard draftStore.drafts.contains(where: { $0.id == id }) else {
            pendingAutosaveFailure = nil
            return
        }

        if let coordinator = transitionCoordinator,
           coordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in
               DispatchQueue.main.async { [weak self] in
                   self?.presentAutosaveFailureIfPossible()
               }
           }) { return }

        composeRightBarButtons()
        if searchController.isActive {
            searchController.isActive = false
        }
        guard presentedViewController == nil,
              searchController.presentingViewController == nil,
              !isBeingPresented, !isBeingDismissed else { return }

        pendingAutosaveFailure = nil
        let alert = UIAlertController(title: "Could not save memo".localized(), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Return to Editing".localized(), style: .default) { [weak self] _ in
            self?.reopenDraft(id: id)
        })
        alert.addAction(UIAlertAction(title: "Close".localized(), style: .cancel))
        present(alert, animated: true)
    }

    @objc private func deleteButtonTapped() {
        let willDeleteMemos = memoListView.collectionView.indexPathsForSelectedItems?.compactMap {
            dataSource?.itemIdentifier(for: $0)
        }
        deleteMemos(willDeleteMemos ?? [])
        toggleEditingMode()
        navigationController?.isToolbarHidden = true
    }

    func deleteMemos(_ memos: [Memo]) {
        do {
            try memoViewModel.delete(memos: memos) { draftStore.remove(id: $0.id) }
        } catch {
            // Any deletions that completed are acknowledged before a refresh error.
        }
        composeRightBarButtons()
    }

    func presentDeleteConfirmation(for memo: Memo) {
        let alert = UIAlertController(
            title: "Delete Memo".localized(),
            message: "Are you sure you want to delete this memo?".localized(),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel".localized(), style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete".localized(), style: .destructive) { [weak self] _ in
            self?.confirmSwipeDelete(memo)
        })
        alertPresenter.present(alert, animated: true)
    }

    func confirmSwipeDelete(_ memo: Memo) {
        animateNextSnapshot = true
        var didDelete = false
        defer { composeRightBarButtons() }
        do {
            try memoViewModel.delete(memos: [memo]) {
                didDelete = true
                draftStore.remove(id: $0.id)
            }
        } catch {
            guard !didDelete else { return }
            animateNextSnapshot = false
            presentAlert(title: "Delete Failed".localized(), message: "Unable to delete memo.".localized())
        }
    }

    @discardableResult
    func togglePin(for memo: Memo) -> Bool {
        do {
            guard var latest = try memoViewModel.latestMemo(id: memo.id) else { return false }
            let requestedPin = !memo.isPinned
            if latest.isPinned == requestedPin {
                try memoViewModel.fetch()
                return true
            }
            latest.isPinned = requestedPin
            return try memoViewModel.update(memo: latest) != nil
        } catch {
            presentAlert(title: "Could not save memo".localized(), message: "Unable to update memo.".localized())
            return false
        }
    }

    func leadingSwipeActionsConfiguration(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !isEditing, let memo = dataSource?.itemIdentifier(for: indexPath) else { return nil }
        let title = memo.isPinned ? "Unpin".localized() : "Pin".localized()
        let imageName = memo.isPinned ? "pin.slash.fill" : "pin.fill"
        let action = UIContextualAction(style: .normal, title: title) { [weak self] _, _, completionHandler in
            guard let self else {
                completionHandler(false)
                return
            }
            self.animateNextSnapshot = true
            let succeeded = self.togglePin(for: memo)
            if !succeeded {
                self.animateNextSnapshot = false
            }
            completionHandler(succeeded)
        }
        action.image = UIImage(systemName: imageName)
        action.backgroundColor = .tkWarning

        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = true
        return configuration
    }

    func trailingSwipeActionsConfiguration(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !isEditing, let memo = dataSource?.itemIdentifier(for: indexPath) else { return nil }
        let action = UIContextualAction(style: .destructive, title: "Delete".localized()) { [weak self] _, _, completionHandler in
            completionHandler(false)
            self?.presentDeleteConfirmation(for: memo)
        }
        action.image = UIImage(systemName: "trash")
        action.backgroundColor = .systemRed

        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    @objc private func doneButtonTapped() {
        memoListView.collectionView.indexPathsForSelectedItems?.forEach {
            memoListView.collectionView.deselectItem(at: $0, animated: true)
        }
        toggleEditingMode()
        navigationController?.isToolbarHidden = true
        composeRightBarButtons()
    }

    @objc private func selectAllButtonTapped() {
        dataSource?.snapshot().itemIdentifiers.forEach {
            let indexPath = dataSource?.indexPath(for: $0)
            memoListView.collectionView.selectItem(
                at: indexPath,
                animated: true,
                scrollPosition: []
            )
        }
    }

    private func exportAllMemos() {
        do {
            let export = try memoViewModel.exportMemos()
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(export.fileName)
            try export.data.write(to: fileURL, options: .atomic)
            presentShareSheet(fileURL: fileURL)
        } catch {
            presentAlert(title: "Export Failed".localized(), message: "Unable to export memos.".localized())
        }
    }

    private func importMemos() {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [MemoBackupDocument.contentType],
            asCopy: true
        )
        picker.delegate = self
        present(picker, animated: true)
    }

    func toggleEditingMode() {
        isEditing.toggle()
        memoListView.collectionView.allowsMultipleSelection = isEditing
        memoListView.collectionView.visibleCells.compactMap { $0 as? MemoCollectionViewCell }.forEach {
            $0.setEditing(isEditing, animated: true)
        }
        composeRightBarButtons()
    }

    private func composeRightBarButtons() {
        let menuItems: [UIAction] = {
            let exportAllMemos = UIAction(title: "Export All Memos".localized(), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.exportAllMemos()
            }
            let importMemos = UIAction(title: "Import Memos".localized(), image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.importMemos()
            }
            let multiSelect = UIAction(title: "Select memo".localized(), image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                self?.navigationController?.isToolbarHidden = false
                self?.toggleEditingMode()
                self?.toolbarItems = [
                    UIBarButtonItem(
                        title: "Select All".localized(),
                        style: .plain,
                        target: self,
                        action: #selector(self?.selectAllButtonTapped)
                    ),
                    UIBarButtonItem(systemItem: .flexibleSpace),
                    UIBarButtonItem(
                        title: "Delete".localized(),
                        style: .plain,
                        target: self,
                        action: #selector(self?.deleteButtonTapped)
                    )
                ]
            }
            let items = [exportAllMemos, importMemos, multiSelect]
            return items
        }()
        let menuChildren: [UIMenuElement] = {
            var elements: [UIMenuElement] = menuItems
            if let syncMenu = makeICloudSyncMenuSection() {
                elements.append(syncMenu)
            }
            return elements
        }()
        let composeButton = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"),
            style: .plain,
            target: self,
            action: #selector(composeButtonTapped)
        )
        composeButton.accessibilityIdentifier = "memo.list.compose"
        let ellipsisButton = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            menu: UIMenu(options: .displayInline, children: menuChildren)
        )
        ellipsisButton.accessibilityIdentifier = "memo.list.more"
        let doneButton = UIBarButtonItem(
            image: UIImage(systemName: "checkmark.circle"),
            style: .plain,
            target: self,
            action: #selector(doneButtonTapped)
        )
        if isEditing {
            navigationItem.rightBarButtonItems = [doneButton]
        } else {
            var buttons = [ellipsisButton, composeButton]
            if !draftStore.drafts.isEmpty {
                let entries = draftStore.drafts.map { draft in
                    let title = [draft.title, draft.rawBody].lazy
                        .flatMap { $0.split(whereSeparator: \.isNewline) }
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .first { !$0.isEmpty }
                    return UIAction(title: title ?? "Untitled Memo".localized()) { [weak self] _ in
                        self?.reopenDraft(id: draft.id)
                    }
                }
                let draftsButton = UIBarButtonItem(
                    image: UIImage(systemName: "clock.arrow.circlepath"),
                    menu: UIMenu(title: "Memo Drafts".localized(), children: entries)
                )
                draftsButton.accessibilityLabel = "Memo Drafts".localized()
                buttons.insert(draftsButton, at: 1)
            }
            navigationItem.rightBarButtonItems = buttons
        }
    }

    private func makeICloudSyncMenuSection() -> UIMenu? {
        guard let memoCloudSync else { return nil }
        if purchases?.state.entitlement == .adFree {
            let statusText = memoSyncMenuStatusText(for: memoCloudSync.syncState)
            let canManualSync = memoCloudSync.isUserSyncEnabled && memoCloudSync.syncState != .syncing
            let syncNow = UIAction(
                title: "Sync Now".localized(),
                image: UIImage(systemName: "arrow.triangle.2.circlepath"),
                attributes: canManualSync ? [] : .disabled
            ) { [weak self] _ in
                Task { await self?.memoCloudSync?.syncNow() }
            }
            let syncSettings = UIAction(
                title: "iCloud Sync Settings".localized(),
                image: UIImage(systemName: "icloud")
            ) { [weak self] _ in
                self?.onOpenICloudSyncSettings?()
            }
            return UIMenu(
                title: String(format: "iCloud Sync · %@".localized(), statusText),
                options: .displayInline,
                children: [syncNow, syncSettings]
            )
        } else {
            let locked = UIAction(
                title: "iCloud Memo Sync (TK8 Pro)".localized(),
                image: UIImage(systemName: "lock.icloud")
            ) { [weak self] _ in
                guard let self else { return }
                self.analytics.log(.memoICloudUpsellTapped(source: .memoMenu))
                self.onOpenUpgrade?()
            }
            return UIMenu(options: .displayInline, children: [locked])
        }
    }

    private func memoSyncMenuStatusText(for state: MemoCloudSyncState) -> String {
        switch state {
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

    private func presentShareSheet(fileURL: URL) {
        let activityViewController = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        activityViewController.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: fileURL)
        }
        if let popover = activityViewController.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        present(activityViewController, animated: true)
    }

    private func presentImportConfirmation(fileURL: URL) {
        importConfirmationURL = fileURL
        let alert = UIAlertController(
            title: "Import Memos".localized(),
            message: "Memos from the selected file will be merged with your current memos. Newer memos with the same ID will replace older ones.".localized(),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel".localized(), style: .cancel) { [weak self] _ in
            self?.importConfirmationURL = nil
        })
        alert.addAction(UIAlertAction(title: "Import".localized(), style: .default) { [weak self] _ in
            guard let self, let url = self.importConfirmationURL else { return }
            self.importConfirmationURL = nil
            self.importMemos(from: url)
        })
        present(alert, animated: true)
    }

    private func importMemos(from fileURL: URL) {
        let shouldStopAccessing = fileURL.startAccessingSecurityScopedResource()
        defer {
            if shouldStopAccessing {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let result = try memoViewModel.importMemos(from: data)
            let message = String(
                format: "Imported %d new memos, updated %d memos, and skipped %d memos.".localized(),
                result.insertedCount,
                result.updatedCount,
                result.skippedCount
            )
            presentAlert(title: "Import Complete".localized(), message: message)
        } catch {
            presentAlert(title: "Import Failed".localized(), message: "Unable to import memos.".localized())
        }
    }

    private var alertPresenter: UIViewController {
        var presenter: UIViewController = self
        if presenter.presentedViewController == nil,
           let navPresented = navigationController?.presentedViewController,
           !navPresented.isBeingDismissed {
            presenter = navPresented
        }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        return presenter
    }

    private func presentAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Accept".localized(), style: .default))
        alertPresenter.present(alert, animated: true)
    }
}

// MARK: - MemoViewController setup Conformance

private extension MemoListViewController {
    func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.automaticallyShowsCancelButton = true
        searchController.searchBar.placeholder = "Search."
        navigationItem.searchController = searchController
        definesPresentationContext = true
    }
}

// MARK: - UISearchBar conformance

extension MemoListViewController: UISearchControllerDelegate {
    func didDismissSearchController(_ searchController: UISearchController) {
        DispatchQueue.main.async { [weak self] in
            self?.presentAutosaveFailureIfPossible()
        }
    }

    func willDismissSearchController(_ searchController: UISearchController) {
        searchAnalyticsTracker.cancel()
        memoViewModel.resetFilter()
    }
}

extension MemoListViewController: UISearchBarDelegate {
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }
}

extension MemoListViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        guard let text = searchController.searchBar.text else { return }
        guard hasLoadedMemos else {
            searchAnalyticsTracker.cancel()
            memoViewModel.filter(by: text)
            return
        }
        searchAnalyticsTracker.textDidChange(to: text)
        memoViewModel.filter(by: text)
    }
}

// MARK: - UICollectionViewDiffableDataSource conformance
private extension MemoListViewController {
    func setupDiffableDataSourece() {
        dataSource = memoDataSource(collectionView: memoListView.collectionView, cellProvider: { [weak self] collectionView, indexPath, memo in
            guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MemoCollectionViewCell.reuseIdentifier, for: indexPath) as? MemoCollectionViewCell else {
                return MemoCollectionViewCell()
            }
            cell.configure(memo: memo, image: self?.characterListViewModel.image(for: memo.characterName))
            cell.setEditing(self?.isEditing ?? false, animated: false)
            return cell
        })
        dataSource?.supplementaryViewProvider = { [weak self]
            collectionView,
            kind,
            indexPath in
            let header = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: MemoSectionHeaderView.reuseIdentifier,
                for: indexPath
            ) as? MemoSectionHeaderView

            let section = self?.dataSource?.snapshot().sectionIdentifiers[indexPath.section]
            header?.configure(section: section ?? .general)
            return header
        }
    }

    func updateSnapshot(for memos: [Memo]) {
        var snapshot = Snapshot()
        let pinned = memos.filter { $0.isPinned }
        let general = memos.filter { !$0.isPinned }
        if !pinned.isEmpty {
            snapshot.appendSections([.pinned])
            snapshot.appendItems(pinned, toSection: .pinned)
        }

        snapshot.appendSections([.general])
        snapshot.appendItems(general, toSection: .general)

        let shouldAnimate = animateNextSnapshot && UIView.areAnimationsEnabled && viewIfLoaded?.window != nil
        animateNextSnapshot = false

        let attemptID = searchAnalyticsTracker.attemptID
        dataSource?.apply(snapshot, animatingDifferences: shouldAnimate) { [weak self] in
            self?.searchAnalyticsTracker.resultsApplied(count: memos.count, for: attemptID)
        }
    }
}

// MARK: - UICollectionViewDelegate Conformance

extension MemoListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if isEditing { return }
        let memo = dataSource?.itemIdentifier(for: indexPath)
        guard let memo else { return }
        openEditor(memo: memo)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        let cell = cell as? MemoCollectionViewCell
        cell?.setEditing(isEditing, animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let memo = dataSource?.itemIdentifier(for: indexPath) else { return nil }

        let config = UIContextMenuConfiguration(
            previewProvider: { [weak self] in
                self?.makeMemoComposeViewController(memo, nil)
            }) { _ in
            MemoMenuFactory.menu(isPinned: memo.isPinned) { [weak self] in
                self?.deleteMemos([memo])
            } togglePin: { [weak self] in
                self?.togglePin(for: memo)
            }
        }
        return config
    }
}

extension MemoListViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let fileURL = urls.first else { return }
        presentImportConfirmation(fileURL: fileURL)
    }
}

enum MemoSection: Int, CaseIterable {
    case pinned
    case general
}

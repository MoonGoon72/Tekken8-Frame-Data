import Combine
import UIKit

@MainActor
final class MemoRecoverySnapshotDetailViewController: UIViewController {
    private static let cellIdentifier = "MemoRecoverySnapshotDetailCell"

    private let viewModel: MemoRecoverySnapshotDetailViewModel
    private weak var activeConfirmationAlert: UIAlertController?
    private var pendingRestoreResult: MemoRecoveryRestoreResult?
    private var subscriptions = Set<AnyCancellable>()

    let tableView: UITableView = {
        let table = UITableView(frame: .zero, style: .insetGrouped)
        table.backgroundColor = .clear
        table.separatorColor = .tkSeparator
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 72
        table.translatesAutoresizingMaskIntoConstraints = false
        return table
    }()

    init(viewModel: MemoRecoverySnapshotDetailViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Snapshot preview".localized()
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .tkBackground

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellIdentifier)

        bindViewModel()
        viewModel.loadMemos()
        tableView.reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingRestoreResult()
    }

    private func bindViewModel() {
        viewModel.$memos
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.tableView.reloadData() }
            }
            .store(in: &subscriptions)
        viewModel.$loadFailed
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.tableView.reloadData() }
            }
            .store(in: &subscriptions)
        viewModel.$isRestoring
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.tableView.reloadData() }
            }
            .store(in: &subscriptions)
    }

    private func confirmRestoreAll() {
        guard viewModel.canRestoreAll else { return }
        let message = String(
            format: "%d memos from this recovery point will be restored. Memos created after this point will be kept, and your current memos will be saved as a new recovery point first.".localized(),
            viewModel.memos.count
        )
        let alert = UIAlertController(
            title: "Restore all memos?".localized(),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel".localized(), style: .cancel))
        alert.addAction(UIAlertAction(title: "Restore".localized(), style: .default) { [weak self] _ in
            guard let self else { return }
            Task { await self.performRestoreAll() }
        })
        activeConfirmationAlert = alert
        present(alert, animated: true)
    }

    private func confirmRestoreSingle(_ memo: Memo) {
        guard !viewModel.isRestoring else { return }
        let title = MemoRecoverySnapshotDetailViewModel.displayTitle(for: memo)
        let character = MemoRecoverySnapshotDetailViewModel.displayCharacterName(memo.characterName)
        let modified = MemoRecoverySnapshotDetailViewModel.formattedModifiedDate(for: memo)
        let preview = MemoRecoverySnapshotDetailViewModel.bodyPreview(for: memo, maxLength: 160)

        var lines = ["\(character) · \(modified)"]
        if !preview.isEmpty {
            lines.append(preview)
        } else {
            lines.append("No body text".localized())
        }
        lines.append("")
        lines.append("Other memos will not be changed, and your current memos will be saved as a new recovery point first.".localized())

        let alert = UIAlertController(
            title: title,
            message: lines.joined(separator: "\n"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel".localized(), style: .cancel))
        alert.addAction(UIAlertAction(title: "Restore this memo".localized(), style: .default) { [weak self] _ in
            guard let self else { return }
            Task { await self.performRestoreSingle(memo) }
        })
        activeConfirmationAlert = alert
        present(alert, animated: true)
    }

    private func performRestoreAll() async {
        let result = await viewModel.restoreAll()
        presentRestoreResult(result)
    }

    private func performRestoreSingle(_ memo: Memo) async {
        let result = await viewModel.restoreSingle(memo)
        presentRestoreResult(result)
    }

    func presentRestoreResult(_ result: MemoRecoveryRestoreResult) {
        pendingRestoreResult = result
        presentPendingRestoreResult()
    }

    private func presentPendingRestoreResult() {
        guard let result = pendingRestoreResult else { return }
        if let presented = presentedViewController {
            if let transition = presented.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                   DispatchQueue.main.async { self?.presentPendingRestoreResult() }
               }) {
                return
            }
            if presented.isBeingDismissed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.presentPendingRestoreResult()
                }
            } else if presented === activeConfirmationAlert {
                presented.dismiss(animated: true) { [weak self] in
                    self?.presentPendingRestoreResult()
                }
            }
            return
        }
        pendingRestoreResult = nil
        switch result {
        case .restored(let count):
            let message = count == 1
                ? "Restored 1 memo.".localized()
                : String(format: "Restored %d memos.".localized(), count)
            let alert = UIAlertController(title: "Restored".localized(), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Accept".localized(), style: .default))
            present(alert, animated: true)
        case .failed:
            let alert = UIAlertController(
                title: "Restore failed".localized(),
                message: "Could not restore memos from this recovery point. Please try again.".localized(),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Accept".localized(), style: .default))
            present(alert, animated: true)
        }
    }
}

extension MemoRecoverySnapshotDetailViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 {
            return 2
        }
        return viewModel.loadFailed ? 1 : viewModel.memos.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "Memos in recovery point".localized() : nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellIdentifier, for: indexPath)
        cell.backgroundColor = .tkSurface
        cell.accessoryType = .none
        cell.selectionStyle = .default

        let selectedBackground = UIView()
        selectedBackground.backgroundColor = .tkMutedSurface
        cell.selectedBackgroundView = selectedBackground

        if indexPath.section == 0 {
            if indexPath.row == 0 {
                cell.selectionStyle = .none
                cell.accessibilityIdentifier = "memo_recovery_snapshot_summary"
                var config = UIListContentConfiguration.subtitleCell()
                config.text = viewModel.formattedCreatedAt
                config.textProperties.font = .preferredFont(forTextStyle: .headline)
                config.textProperties.color = .tkPrimaryText
                config.textProperties.numberOfLines = 0
                config.secondaryText = viewModel.summaryDetailText
                config.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
                config.secondaryTextProperties.color = .tkSecondaryText
                config.secondaryTextProperties.numberOfLines = 0
                cell.contentConfiguration = config
                return cell
            }

            cell.accessibilityIdentifier = "memo_recovery_restore_all"
            var config = cell.defaultContentConfiguration()
            config.text = "Restore all memos".localized()
            config.textProperties.font = .preferredFont(forTextStyle: .body)
            config.textProperties.color = viewModel.canRestoreAll ? .tkRed : .tkSecondaryText
            config.textProperties.numberOfLines = 0
            config.image = UIImage(systemName: "arrow.counterclockwise.circle.fill")
            config.imageProperties.tintColor = viewModel.canRestoreAll ? .tkRed : .tkSecondaryText
            config.imageToTextPadding = 12
            cell.contentConfiguration = config
            cell.isUserInteractionEnabled = viewModel.canRestoreAll
            return cell
        }

        if viewModel.loadFailed {
            cell.selectionStyle = .none
            var config = cell.defaultContentConfiguration()
            config.text = "Could not load memos from this recovery point.".localized()
            config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
            config.textProperties.color = .tkSecondaryText
            config.textProperties.numberOfLines = 0
            cell.contentConfiguration = config
            return cell
        }

        let memo = viewModel.memos[indexPath.row]
        cell.accessibilityIdentifier = "memo_recovery_memo_row_\(indexPath.row)"
        cell.isUserInteractionEnabled = !viewModel.isRestoring
        cell.accessoryType = .disclosureIndicator
        cell.tintColor = .tkSecondaryText

        var config = UIListContentConfiguration.subtitleCell()
        config.text = MemoRecoverySnapshotDetailViewModel.displayTitle(for: memo)
        config.textProperties.font = .preferredFont(forTextStyle: .body)
        config.textProperties.color = .tkPrimaryText
        config.textProperties.numberOfLines = 0

        let character = MemoRecoverySnapshotDetailViewModel.displayCharacterName(memo.characterName)
        let modified = MemoRecoverySnapshotDetailViewModel.formattedModifiedDate(for: memo)
        let preview = MemoRecoverySnapshotDetailViewModel.bodyPreview(for: memo)
        config.secondaryText = preview.isEmpty ? "\(character) · \(modified)" : "\(character) · \(modified)\n\(preview)"
        config.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        config.secondaryTextProperties.color = .tkSecondaryText
        config.secondaryTextProperties.numberOfLines = 0

        config.image = UIImage(systemName: memo.isPinned ? "pin.fill" : "doc.text")
        config.imageProperties.tintColor = memo.isPinned ? .tkRed : .tkSecondaryText
        config.imageToTextPadding = 12
        cell.contentConfiguration = config
        return cell
    }
}

extension MemoRecoverySnapshotDetailViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            if indexPath.row == 1 {
                confirmRestoreAll()
            }
            return
        }
        guard !viewModel.loadFailed, indexPath.row < viewModel.memos.count else { return }
        confirmRestoreSingle(viewModel.memos[indexPath.row])
    }
}

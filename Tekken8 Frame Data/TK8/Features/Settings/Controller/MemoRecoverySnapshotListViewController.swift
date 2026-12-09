import Combine
import UIKit

@MainActor
final class MemoRecoverySnapshotListViewController: UIViewController {
    private static let cellIdentifier = "MemoRecoverySnapshotCell"

    private let viewModel: MemoRecoverySnapshotListViewModel
    private let makeDetailViewController: (MemoRecoverySnapshotSummary) -> MemoRecoverySnapshotDetailViewController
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

    private let emptyStateView: UIView = {
        let container = UIView()
        container.accessibilityIdentifier = "memo_recovery_empty_state"

        let icon = UIImageView(image: UIImage(systemName: "clock.arrow.circlepath"))
        icon.tintColor = .tkSecondaryText
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false

        let titleLabel = UILabel()
        titleLabel.text = "No recovery points yet".localized()
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .tkPrimaryText
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        let detailLabel = UILabel()
        detailLabel.text = "Recovery points are created automatically before your first sync, before remote overwrites or deletions, and before a restore.".localized()
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .tkSecondaryText
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [icon, titleLabel, detailLabel])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            icon.heightAnchor.constraint(equalToConstant: 40),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28)
        ])
        return container
    }()

    init(
        viewModel: MemoRecoverySnapshotListViewModel,
        makeDetailViewController: @escaping (MemoRecoverySnapshotSummary) -> MemoRecoverySnapshotDetailViewController
    ) {
        self.viewModel = viewModel
        self.makeDetailViewController = makeDetailViewController
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Recovery points".localized()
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
        tableView.backgroundView = emptyStateView

        viewModel.$snapshots
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateUI() }
            }
            .store(in: &subscriptions)

        viewModel.reload()
        updateUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.reload()
        updateUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        viewModel.logScreenViewed()
    }

    private func updateUI() {
        emptyStateView.isHidden = !viewModel.snapshots.isEmpty
        tableView.reloadData()
    }
}

extension MemoRecoverySnapshotListViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int {
        viewModel.snapshots.isEmpty ? 0 : 1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        viewModel.snapshots.count
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "Snapshots are saved automatically on this device before major sync changes or restores. They are kept for up to 30 days (max 20) and are not uploaded to iCloud.".localized()
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellIdentifier, for: indexPath)
        let snapshot = viewModel.snapshots[indexPath.row]

        cell.backgroundColor = .tkSurface
        cell.accessibilityIdentifier = "memo_recovery_snapshot_row_\(indexPath.row)"

        var config = UIListContentConfiguration.subtitleCell()
        config.text = viewModel.formattedDate(for: snapshot)
        config.textProperties.font = .preferredFont(forTextStyle: .body)
        config.textProperties.color = .tkPrimaryText
        config.textProperties.numberOfLines = 0
        config.secondaryText = viewModel.subtitle(for: snapshot)
        config.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        config.secondaryTextProperties.color = .tkSecondaryText
        config.secondaryTextProperties.numberOfLines = 0
        config.image = UIImage(systemName: "clock.arrow.circlepath")
        config.imageProperties.tintColor = .tkSecondaryText
        config.imageToTextPadding = 12
        cell.contentConfiguration = config

        cell.accessoryType = .disclosureIndicator
        cell.tintColor = .tkSecondaryText

        let selectedBackground = UIView()
        selectedBackground.backgroundColor = .tkMutedSurface
        cell.selectedBackgroundView = selectedBackground
        return cell
    }
}

extension MemoRecoverySnapshotListViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < viewModel.snapshots.count,
              let navigation = navigationController,
              navigation.topViewController === self else { return }
        let snapshot = viewModel.snapshots[indexPath.row]
        navigation.pushViewController(makeDetailViewController(snapshot), animated: true)
    }
}

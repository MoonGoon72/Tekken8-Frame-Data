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

    private lazy var emptyStateView = Self.makeStateView(
        identifier: "memo_recovery_empty_state",
        symbol: "clock.arrow.circlepath",
        title: "No recovery points yet".localized(),
        detail: "Recovery points are created automatically before your first sync, before remote overwrites or deletions, and before a restore.".localized()
    )

    private lazy var errorStateView: UIView = {
        let retryButton = UIButton(type: .system)
        retryButton.setTitle("Retry".localized(), for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.titleLabel?.numberOfLines = 0
        retryButton.titleLabel?.textAlignment = .center
        retryButton.accessibilityIdentifier = "memo_recovery_retry_button"
        retryButton.addTarget(self, action: #selector(retryLoading), for: .touchUpInside)
        retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return Self.makeStateView(
            identifier: "memo_recovery_error_state",
            symbol: "exclamationmark.circle",
            title: "Could not load recovery points".localized(),
            detail: "The recovery point list is unavailable. Try loading it again.".localized(),
            action: retryButton
        )
    }()

    private static func makeStateView(
        identifier: String,
        symbol: String,
        title: String,
        detail: String,
        action: UIButton? = nil
    ) -> UIView {
        let container = UIScrollView()
        container.accessibilityIdentifier = identifier

        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = .tkSecondaryText
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .tkPrimaryText
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        let detailLabel = UILabel()
        detailLabel.text = detail
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .tkSecondaryText
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [icon, titleLabel, detailLabel])
        if let action {
            stack.addArrangedSubview(action)
        }
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        let content = container.contentLayoutGuide
        let frame = container.frameLayoutGuide
        let preferredHeight = content.heightAnchor.constraint(equalTo: frame.heightAnchor)
        preferredHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            icon.heightAnchor.constraint(equalToConstant: 40),
            preferredHeight,
            content.heightAnchor.constraint(greaterThanOrEqualTo: frame.heightAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            content.widthAnchor.constraint(equalTo: frame.widthAnchor)
        ])
        return container
    }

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
        viewModel.$snapshots.combineLatest(viewModel.$loadFailed)
            .sink { [weak self] _, _ in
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

    @objc private func retryLoading() {
        viewModel.reload()
        updateUI()
    }

    private func updateUI() {
        let background: UIView?
        if viewModel.loadFailed {
            background = errorStateView
        } else {
            background = viewModel.snapshots.isEmpty ? emptyStateView : nil
        }
        if tableView.backgroundView !== background {
            tableView.backgroundView = background
        }
        tableView.isScrollEnabled = background == nil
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

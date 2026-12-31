import Combine
import UIKit

@MainActor
final class MemoCloudSyncSettingsViewController: UIViewController {
    private let viewModel: MemoCloudSyncSettingsViewModel
    private let makePurchaseNotice: () -> PurchaseNoticeViewController
    private let makeRecoverySnapshots: (() -> UIViewController)?
    private var subscriptions = Set<AnyCancellable>()

    private let statusIcon = UIImageView()
    private let statusTitleLabel = PurchaseScreenLayout.label("", style: .title3)
    private let statusDetailLabel = PurchaseScreenLayout.label("", style: .subheadline, secondary: true)

    private let proControlsStack = UIStackView()
    private let toggleRowStack = UIStackView()
    private let syncSwitch = UISwitch()
    private let syncNowButton = UIButton(type: .system)
    private let recoveryButton = UIButton(type: .system)

    private let lockedControlsStack = UIStackView()
    private let upgradeButton = UIButton(type: .system)

    init(
        viewModel: MemoCloudSyncSettingsViewModel,
        makePurchaseNotice: @escaping () -> PurchaseNoticeViewController,
        makeRecoverySnapshots: (() -> UIViewController)? = nil
    ) {
        self.viewModel = viewModel
        self.makePurchaseNotice = makePurchaseNotice
        self.makeRecoverySnapshots = makeRecoverySnapshots
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "iCloud memo sync".localized()
        navigationItem.largeTitleDisplayMode = .never

        let stack = PurchaseScreenLayout.installScroll(in: self)
        stack.addArrangedSubview(makeStatusCard())
        stack.addArrangedSubview(makeProControls())
        stack.addArrangedSubview(makeLockedControls())

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: MemoCloudSyncSettingsViewController, _) in
            self.updateToggleRowAxis()
        }

        bindViewModel()
        updateToggleRowAxis()
        updateUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        viewModel.logScreenViewed()
    }

    private func makeStatusCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .tkSurface
        card.layer.cornerRadius = 20
        card.accessibilityIdentifier = "memo_icloud_status_card"

        statusIcon.contentMode = .scaleAspectFit
        statusIcon.isAccessibilityElement = false
        statusTitleLabel.textAlignment = .center
        statusTitleLabel.accessibilityTraits.insert(.header)
        statusTitleLabel.accessibilityIdentifier = "memo_icloud_status_title"
        statusDetailLabel.textAlignment = .center
        statusDetailLabel.accessibilityIdentifier = "memo_icloud_status_detail"

        let content = UIStackView(arrangedSubviews: [statusIcon, statusTitleLabel, statusDetailLabel])
        content.axis = .vertical
        content.alignment = .fill
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            statusIcon.heightAnchor.constraint(equalToConstant: 40)
        ])
        return card
    }

    private func makeProControls() -> UIView {
        proControlsStack.axis = .vertical
        proControlsStack.spacing = 16
        proControlsStack.accessibilityIdentifier = "memo_icloud_pro_controls"

        let toggleCard = UIView()
        toggleCard.backgroundColor = .tkSurface
        toggleCard.layer.cornerRadius = 16

        let toggleLabel = PurchaseScreenLayout.label("iCloud memo sync", style: .body)
        toggleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        syncSwitch.accessibilityLabel = toggleLabel.text
        syncSwitch.onTintColor = .tkRed
        syncSwitch.accessibilityIdentifier = "memo_icloud_sync_switch"
        syncSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        syncSwitch.setContentHuggingPriority(.required, for: .horizontal)
        syncSwitch.addTarget(self, action: #selector(syncSwitchChanged), for: .valueChanged)

        toggleRowStack.addArrangedSubview(toggleLabel)
        toggleRowStack.addArrangedSubview(syncSwitch)
        toggleRowStack.spacing = 12
        toggleRowStack.translatesAutoresizingMaskIntoConstraints = false
        toggleCard.addSubview(toggleRowStack)

        NSLayoutConstraint.activate([
            toggleRowStack.topAnchor.constraint(equalTo: toggleCard.topAnchor, constant: 14),
            toggleRowStack.bottomAnchor.constraint(equalTo: toggleCard.bottomAnchor, constant: -14),
            toggleRowStack.leadingAnchor.constraint(equalTo: toggleCard.leadingAnchor, constant: 16),
            toggleRowStack.trailingAnchor.constraint(equalTo: toggleCard.trailingAnchor, constant: -16)
        ])

        PurchaseScreenLayout.configure(syncNowButton, title: "Sync Now", identifier: "memo_icloud_sync_now", primary: true) { [weak self] in
            guard let self else { return }
            Task { await self.viewModel.syncNow() }
        }

        PurchaseScreenLayout.configure(recoveryButton, title: "Recovery points", identifier: "memo_icloud_recovery_points") { [weak self] in
            guard let self, let makeRecovery = self.makeRecoverySnapshots,
                  let navigation = self.navigationController,
                  navigation.topViewController === self else { return }
            navigation.pushViewController(makeRecovery(), animated: true)
        }
        recoveryButton.isHidden = makeRecoverySnapshots == nil

        let footnote = PurchaseScreenLayout.label(
            "Turning off sync keeps all memos on this device and does not delete iCloud data.",
            style: .footnote,
            secondary: true
        )
        footnote.textAlignment = .center

        proControlsStack.addArrangedSubview(toggleCard)
        proControlsStack.addArrangedSubview(syncNowButton)
        proControlsStack.addArrangedSubview(recoveryButton)
        proControlsStack.addArrangedSubview(footnote)
        return proControlsStack
    }

    private func makeLockedControls() -> UIView {
        lockedControlsStack.axis = .vertical
        lockedControlsStack.spacing = 12
        lockedControlsStack.accessibilityIdentifier = "memo_icloud_locked_controls"

        PurchaseScreenLayout.configure(upgradeButton, title: "Learn about TK8 Pro", identifier: "memo_icloud_upgrade_cta", primary: true) { [weak self] in
            guard let self,
                  let navigation = self.navigationController,
                  navigation.topViewController === self else { return }
            self.viewModel.logUpsellTapped()
            navigation.pushViewController(self.makePurchaseNotice(), animated: true)
        }
        lockedControlsStack.addArrangedSubview(upgradeButton)
        return lockedControlsStack
    }

    private func bindViewModel() {
        viewModel.$entitlement
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateUI() }
            }
            .store(in: &subscriptions)
        viewModel.$syncState
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateUI() }
            }
            .store(in: &subscriptions)
        viewModel.$isSyncEnabled
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateUI() }
            }
            .store(in: &subscriptions)
        viewModel.$isSyncingNow
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateUI() }
            }
            .store(in: &subscriptions)
    }

    private func updateToggleRowAxis() {
        let isAccessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        toggleRowStack.axis = isAccessibility ? .vertical : .horizontal
        toggleRowStack.alignment = isAccessibility ? .leading : .center
    }

    private func updateUI() {
        let unlocked = viewModel.isUnlocked
        statusIcon.image = UIImage(systemName: viewModel.statusSymbolName)
        statusIcon.tintColor = statusTintColor()
        statusTitleLabel.text = viewModel.statusTitle
        statusDetailLabel.text = viewModel.statusDetail

        proControlsStack.isHidden = !unlocked
        lockedControlsStack.isHidden = unlocked

        if syncSwitch.isOn != viewModel.isSyncEnabled {
            syncSwitch.setOn(viewModel.isSyncEnabled, animated: false)
        }
        syncNowButton.isEnabled = viewModel.canSyncNow
        syncNowButton.configuration?.title = (viewModel.isSyncingNow || viewModel.syncState == .syncing ? "Syncing…" : "Sync Now").localized()
    }

    private func statusTintColor() -> UIColor {
        guard viewModel.isUnlocked else { return .tkRed }
        switch viewModel.syncState {
        case .idle:
            return .systemGreen
        case .disabled, .locked:
            return .tkSecondaryText
        case .syncing:
            return .tkRed
        case .accountUnavailable, .error:
            return .systemOrange
        }
    }

    @objc private func syncSwitchChanged() {
        viewModel.setSyncEnabled(syncSwitch.isOn)
    }
}

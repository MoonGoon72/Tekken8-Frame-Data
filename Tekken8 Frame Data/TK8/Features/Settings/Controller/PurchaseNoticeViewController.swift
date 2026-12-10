import Combine
import UIKit

/// 혜택과 실제 가격을 먼저 보여주는 광고 제거 구매 화면.
@MainActor
final class PurchaseNoticeViewController: UIViewController {
    private let viewModel: SettingsPurchaseViewModel
    private let contact: (UIViewController) -> Void
    private var subscriptions = Set<AnyCancellable>()
    private let purchaseButton = UIButton(type: .system)
    private let restoreButton = UIButton(type: .system)
    private let retryButton = UIButton(type: .system)
    private let statusLabel = PurchaseScreenLayout.label("", style: .subheadline, secondary: true)
    private let headline = PurchaseScreenLayout.label("Upgrade to TK8 Pro", style: .title2)
    private let summary = PurchaseScreenLayout.label("Enjoy an ad-free experience and keep your memos synced across devices.", style: .subheadline, secondary: true)
    private let paymentNote = PurchaseScreenLayout.label("One-time purchase. No automatic renewal.", style: .footnote, secondary: true)
    private let priceComparisonLabel = PurchaseScreenLayout.label("", style: .subheadline, secondary: true)
    private let icon = UIImageView()
    var onFirstAppearance: (() -> Void)?

    init(viewModel: SettingsPurchaseViewModel, contact: @escaping (UIViewController) -> Void) {
        self.viewModel = viewModel
        self.contact = contact
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "TK8 Pro".localized()
        navigationItem.largeTitleDisplayMode = .never
        let stack = PurchaseScreenLayout.installScroll(in: self)
        stack.addArrangedSubview(makeBenefitCard())
        statusLabel.textAlignment = .center
        statusLabel.accessibilityTraits.insert(.updatesFrequently)
        statusLabel.accessibilityIdentifier = "ad_removal_status"
        stack.addArrangedSubview(statusLabel)
        priceComparisonLabel.textAlignment = .center
        priceComparisonLabel.accessibilityIdentifier = "ad_removal_price_comparison"
        priceComparisonLabel.isAccessibilityElement = true
        stack.addArrangedSubview(priceComparisonLabel)
        PurchaseScreenLayout.configure(purchaseButton, title: "TK8 Pro", identifier: "ad_removal_buy", primary: true) { [weak self] in
            guard let self, self.viewModel.canPurchase else { return }
            Task { await self.viewModel.buy() }
        }
        stack.addArrangedSubview(purchaseButton)
        paymentNote.textAlignment = .center
        stack.addArrangedSubview(paymentNote)
        PurchaseScreenLayout.configure(retryButton, title: "Check purchases and price again", identifier: "ad_removal_retry") { [weak self] in
            guard let self else { return }
            Task { await self.viewModel.prepare() }
        }
        stack.addArrangedSubview(retryButton)
        let secondaryActions = UIStackView()
        secondaryActions.axis = .vertical
        secondaryActions.spacing = 0
        PurchaseScreenLayout.configure(restoreButton, title: "Restore purchases", identifier: "ad_removal_restore") { [weak self] in
            guard let self else { return }
            Task { await self.viewModel.restore() }
        }
        secondaryActions.addArrangedSubview(restoreButton)
        let information = UIButton(type: .system)
        PurchaseScreenLayout.configure(information, title: "Purchase and refund information", identifier: "ad_removal_information") { [weak self] in
            guard let self, let navigationController = self.navigationController,
                  navigationController.topViewController === self else { return }
            let details = PurchaseInformationViewController(contact: self.contact)
            navigationController.pushViewController(details, animated: true)
        }
        secondaryActions.addArrangedSubview(information)
        stack.addArrangedSubview(secondaryActions)
        viewModel.$state.sink { [weak self] _ in
            // @Published는 대입 전에 알린다. 다음 메인 큐에서 최신 값을 읽는다.
            DispatchQueue.main.async { self?.updateState() }
        }.store(in: &subscriptions)
        viewModel.$isPreparing.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateState() }
        }.store(in: &subscriptions)
        viewModel.$priceComparison.sink { [weak self] comparison in
            self?.updatePriceComparison(comparison)
        }.store(in: &subscriptions)
        viewModel.$message.compactMap { $0 }.sink { [weak self] _ in
            DispatchQueue.main.async { self?.presentPendingPurchaseMessage() }
        }.store(in: &subscriptions)
        updateState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.requireFreshPrice()
        updateState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if navigationController?.topViewController === self, viewIfLoaded?.window != nil {
            let didAppear = onFirstAppearance
            onFirstAppearance = nil
            didAppear?()
        }
        presentPendingPurchaseMessage()
        Task { await viewModel.prepare() }
    }

    private func updatePriceComparison(_ comparison: AdRemovalPriceComparison?) {
        priceComparisonLabel.text = comparison.map {
            String(format: "Previously %1$@ · Now %2$@".localized(), $0.previousDisplayPrice, $0.currentDisplayPrice)
        }
        priceComparisonLabel.isHidden = comparison == nil
    }

    private func makeBenefitCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .tkSurface
        card.layer.cornerRadius = 20
        let benefitsStack = UIStackView(arrangedSubviews: [
            makeBenefitRow(
                symbol: "eye.slash",
                title: "Ad-free experience",
                detail: "Remove banner ads and ads in the move list.",
                identifier: "tk8_pro_benefit_ads"
            ),
            makeBenefitRow(
                symbol: "icloud",
                title: "iCloud memo sync",
                detail: "Automatically sync memos across your Apple devices with automatic local recovery snapshots.",
                identifier: "tk8_pro_benefit_icloud"
            )
        ])
        benefitsStack.axis = .vertical
        benefitsStack.spacing = 12
        let content = UIStackView(arrangedSubviews: [icon, headline, summary, benefitsStack])
        content.axis = .vertical
        content.alignment = .fill
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        headline.textAlignment = .center
        headline.accessibilityTraits.insert(.header)
        summary.textAlignment = .center
        icon.tintColor = .tkRed
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            icon.heightAnchor.constraint(equalToConstant: 44)
        ])
        return card
    }

    private func makeBenefitRow(symbol: String, title: String, detail: String, identifier: String) -> UIView {
        let row = UIView()
        row.backgroundColor = .tkMutedSurface
        row.layer.cornerRadius = 14
        row.accessibilityIdentifier = identifier

        let symbolView = UIImageView(image: UIImage(systemName: symbol))
        symbolView.tintColor = .tkRed
        symbolView.contentMode = .scaleAspectFit
        symbolView.isAccessibilityElement = false
        symbolView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = PurchaseScreenLayout.label(title, style: .headline)
        let detailLabel = PurchaseScreenLayout.label(detail, style: .footnote, secondary: true)
        let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = 4

        let horizontal = UIStackView(arrangedSubviews: [symbolView, textStack])
        horizontal.axis = .horizontal
        horizontal.alignment = .top
        horizontal.spacing = 12
        horizontal.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(horizontal)

        NSLayoutConstraint.activate([
            symbolView.widthAnchor.constraint(equalToConstant: 24),
            symbolView.heightAnchor.constraint(equalToConstant: 24),
            horizontal.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            horizontal.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12),
            horizontal.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
            horizontal.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12)
        ])
        return row
    }

    private func updateState() {
        let state = viewModel.state
        let displayPrice = viewModel.displayPrice
        let purchased = state.entitlement == .adFree
        headline.text = (purchased ? "TK8 Pro is active" : "Upgrade to TK8 Pro").localized()
        summary.text = (purchased ? "Ad removal is active, and iCloud memo sync is available." : "Enjoy an ad-free experience and keep your memos synced across devices.").localized()
        icon.image = UIImage(systemName: purchased ? "checkmark.circle.fill" : "sparkles")
        icon.tintColor = purchased ? .systemGreen : .tkRed
        paymentNote.isHidden = purchased
        statusLabel.text = viewModel.purchaseDetail
        statusLabel.isHidden = (purchased && state.operation != .restoring) || viewModel.canPurchase
        purchaseButton.configuration?.title = displayPrice.map {
            String(format: "Get TK8 Pro for %@".localized(), $0)
        } ?? (viewModel.isPreparing || state.entitlement == .checking ? "Loading price…" : "TK8 Pro").localized()
        purchaseButton.isEnabled = viewModel.canPurchase
        purchaseButton.isHidden = purchased
        restoreButton.isEnabled = !state.isBusy && !viewModel.isPreparing
        retryButton.isHidden = !viewModel.shouldOfferRetry
    }

    private func presentPendingPurchaseMessage() {
        guard navigationController?.topViewController === self,
              viewIfLoaded?.window != nil, presentedViewController == nil,
              !isBeingDismissed, let message = viewModel.message else { return }
        PurchaseScreenLayout.showMessage(message, from: self)
        viewModel.clearMessage()
    }
}

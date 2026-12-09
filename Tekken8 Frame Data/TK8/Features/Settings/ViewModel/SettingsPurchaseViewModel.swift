import Combine
import Foundation

@MainActor
final class SettingsPurchaseViewModel {
    @Published private(set) var state: AdRemovalPurchaseState
    @Published private(set) var message: String?
    @Published private(set) var isPreparing = false
    @Published private(set) var priceComparison: AdRemovalPriceComparison?
    private let purchases: any AdRemovalPurchasing
    private let priceCampaign: (any AdRemovalPriceCampaignProviding)?
    private var subscription: AnyCancellable?
    private var hasPrepared = false

    init(purchases: any AdRemovalPurchasing, priceCampaign: (any AdRemovalPriceCampaignProviding)? = nil) {
        self.purchases = purchases
        self.priceCampaign = priceCampaign
        state = purchases.state
        subscription = purchases.statePublisher.sink { [weak self] in self?.state = $0 }
        if let priceCampaign {
            $state.combineLatest($isPreparing, priceCampaign.activityPublisher)
                .map { [weak self] state, isPreparing, isActive in
                    guard isActive, !isPreparing, self?.hasPrepared == true,
                          state.isConfirmedNotPurchased else { return nil }
                    return priceCampaign.comparison(for: state.price)
                }
                .removeDuplicates()
                .assign(to: &$priceComparison)
        }
    }

    var displayPrice: String? {
        guard priceCampaign == nil || (hasPrepared && !isPreparing) else { return nil }
        return state.displayPrice
    }

    var canPurchase: Bool {
        state.isConfirmedNotPurchased && displayPrice != nil && !state.isBusy && !state.pending && !isPreparing
    }

    var shouldOfferRetry: Bool {
        hasPrepared && !isPreparing && !state.isCheckingEntitlement && state.product != .loading &&
            !state.isBusy && !state.pending &&
            (state.entitlement == .unknown || (state.entitlement == .notPurchased && displayPrice == nil))
    }

    var purchaseDetail: String {
        if state.operation == .purchasing { return "Purchasing…".localized() }
        if state.operation == .restoring { return "Restoring purchases…".localized() }
        if state.entitlement == .adFree { return "TK8 Pro active".localized() }
        if state.entitlement == .unknown && state.verificationFailure != nil {
            return "We could not verify your purchase. Do not buy again. Check purchases again, restore purchases, or contact the developer.".localized()
        }
        if state.pending { return "Awaiting purchase approval".localized() }
        if state.isCheckingEntitlement && !isPreparing { return "Checking purchases…".localized() }
        if state.entitlement == .notPurchased &&
            (isPreparing || state.product == .loading || (!hasPrepared && displayPrice == nil)) {
            return "Loading price…".localized()
        }
        switch state.entitlement {
        case .checking: return "Checking purchases…".localized()
        case .unknown: return "Unable to verify purchases. Tap to retry.".localized()
        default: return displayPrice ?? "Price unavailable. Tap to retry.".localized()
        }
    }

    func requireFreshPrice() {
        guard priceCampaign != nil else { return }
        hasPrepared = false
        priceComparison = nil
    }

    func prepare() async {
        guard !isPreparing else { return }
        isPreparing = true
        defer {
            hasPrepared = true
            isPreparing = false
        }
        await purchases.refresh()
        await purchases.loadProduct()
    }

    func buy() async { show(await purchases.purchase()) }
    func restore() async { show(await purchases.restore()) }
    func clearMessage() { message = nil }

    private func show(_ result: AdRemovalActionResult) {
        switch result {
        case .purchased: message = "TK8 Pro is now active. Ads have been removed and iCloud memo sync is available.".localized()
        case .restored: message = "Your TK8 Pro purchase has been restored.".localized()
        case .noPurchases: message = "No TK8 Pro purchase was found for this Apple Account.".localized()
        case .pending: message = "Your purchase is awaiting approval. TK8 Pro will be enabled once it is confirmed.".localized()
        case .verificationFailed: message = "We could not verify your purchase. Do not buy again. Check purchases again, restore purchases, or contact the developer.".localized()
        case .failed: message = "Unable to complete the request. Please try again or contact support.".localized()
        case .cancelled, .busy: break
        }
    }
}

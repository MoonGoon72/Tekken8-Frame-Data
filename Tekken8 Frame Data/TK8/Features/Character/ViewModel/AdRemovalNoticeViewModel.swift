import Combine

@MainActor
final class AdRemovalNoticeViewModel {
    enum Notice: Equatable {
        case general
        case priceReduction(AdRemovalPriceComparison)
    }

    @Published private(set) var notice: Notice?

    private let purchases: any AdRemovalPurchasing
    private let repository: any AdRemovalNoticeRepository
    private let priceCampaign: (any AdRemovalPriceCampaignProviding)?
    private let hasCompletedOnboardingBeforeLaunch: Bool
    private var purchaseState: AdRemovalPurchaseState
    private var subscriptions = Set<AnyCancellable>()
    private var priceTask: Task<Void, Never>?
    private var hasCheckedPriceForBanner = false
    private var isBannerVisible = false
    private var isCampaignActive: Bool
    private var consumedGeneral: Bool
    private var consumedCampaign: Bool

    init(purchases: any AdRemovalPurchasing, repository: any AdRemovalNoticeRepository,
         priceCampaign: (any AdRemovalPriceCampaignProviding)? = nil, hasCompletedOnboardingBeforeLaunch: Bool = false) {
        self.purchases = purchases
        self.repository = repository
        self.priceCampaign = priceCampaign
        self.hasCompletedOnboardingBeforeLaunch = hasCompletedOnboardingBeforeLaunch
        purchaseState = purchases.state
        consumedGeneral = repository.isConsumed
        consumedCampaign = priceCampaign.map { repository.isCampaignConsumed($0.id) } ?? false
        isCampaignActive = priceCampaign?.isActive == true

        purchases.statePublisher.sink { [weak self] state in
            guard let self else { return }
            self.purchaseState = state
            self.updateNotice()
        }.store(in: &subscriptions)
        priceCampaign?.activityPublisher.removeDuplicates().sink { [weak self] isActive in
            guard let self else { return }
            self.isCampaignActive = isActive
            self.updateNotice()
        }.store(in: &subscriptions)
    }

    deinit { priceTask?.cancel() }

    func setBannerVisible(_ isVisible: Bool) {
        isBannerVisible = isVisible
        updateNotice()
    }

    func consume(_ handledNotice: Notice? = nil) {
        guard let handledNotice = handledNotice ?? notice else { return }
        switch handledNotice {
        case .general:
            consumedGeneral = true
            repository.consume()
        case .priceReduction(let comparison):
            consumedCampaign = true
            repository.consumeCampaign(comparison.campaignID)
        }
        updateNotice()
    }

    private func updateNotice() {
        let shouldEvaluateCampaign = isCampaignActive && hasCompletedOnboardingBeforeLaunch
        let canCheckPrice = shouldEvaluateCampaign && (!consumedCampaign || !consumedGeneral)
            && isBannerVisible && purchaseState.isConfirmedNotPurchased
        if canCheckPrice, priceTask == nil, !hasCheckedPriceForBanner {
            priceTask = Task { [weak self, purchases] in
                await purchases.loadProduct()
                guard !Task.isCancelled, let self else { return }
                self.priceTask = nil
                self.hasCheckedPriceForBanner = true
                self.updateNotice()
            }
        } else if !canCheckPrice {
            priceTask?.cancel()
            priceTask = nil
            hasCheckedPriceForBanner = false
        }

        let nextNotice: Notice?
        if shouldEvaluateCampaign, let priceCampaign {
            if canCheckPrice, hasCheckedPriceForBanner, let countryCode = purchaseState.price?.storefront?.countryCode {
                if !priceCampaign.includesStorefront(countryCode) {
                    nextNotice = consumedGeneral ? nil : .general
                } else {
                    nextNotice = consumedCampaign ? nil : priceCampaign.comparison(for: purchaseState.price).map(Notice.priceReduction)
                }
            } else {
                nextNotice = nil
            }
        } else {
            nextNotice = !consumedGeneral && purchaseState.entitlement == .notPurchased ? .general : nil
        }
        if nextNotice != notice { notice = nextNotice }
    }
}

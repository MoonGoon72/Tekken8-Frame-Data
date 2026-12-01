import Combine
import UIKit

@MainActor
protocol AdRemovalPriceCampaignProviding {
    var id: String { get }
    var isActive: Bool { get }
    var activityPublisher: AnyPublisher<Bool, Never> { get }
    func includesStorefront(_ countryCode: String) -> Bool
    func comparison(for product: AdRemovalProductPrice?) -> AdRemovalPriceComparison?
}

@MainActor
final class AdRemovalPriceCampaign: AdRemovalPriceCampaignProviding {
    struct Configuration: Decodable {
        let id: String
        let enabled: Bool
        let startsAt: Date?
        let endsAt: Date?
        let storefronts: [String: AdRemovalCampaignPrices]

        var period: Range<Date>? {
            guard enabled, !id.isEmpty, !storefronts.isEmpty,
                  let startsAt, let endsAt, startsAt < endsAt else { return nil }
            return startsAt..<endsAt
        }
    }

    @Published private(set) var isActive = false
    var activityPublisher: AnyPublisher<Bool, Never> { $isActive.eraseToAnyPublisher() }

    private let configuration: Configuration
    private let now: () -> Date
    private var boundaryTimer: Timer?
    private var timeChanges: AnyCancellable?

    init(configuration: Configuration, now: @escaping () -> Date = Date.init) {
        self.configuration = configuration
        self.now = now
        guard configuration.period != nil else { return }
        timeChanges = NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification))
            .sink { [weak self] _ in self?.updateActivity() }
        updateActivity()
    }

    deinit { boundaryTimer?.invalidate() }

    static func load(from bundle: Bundle = .main) -> AdRemovalPriceCampaign? {
        guard let url = bundle.url(forResource: "AdRemovalPriceCampaign", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let configuration = try? decoder.decode(Configuration.self, from: data) else { return nil }
        return AdRemovalPriceCampaign(configuration: configuration)
    }

    var id: String { configuration.id }

    func includesStorefront(_ countryCode: String) -> Bool {
        configuration.storefronts[countryCode] != nil
    }

    func comparison(for product: AdRemovalProductPrice?) -> AdRemovalPriceComparison? {
        guard configuration.period?.contains(now()) == true,
              let product, let storefront = product.storefront,
              let prices = configuration.storefronts[storefront.countryCode] else { return nil }
        return AdRemovalPriceComparison(campaignID: id, prices: prices, product: product)
    }

    private func updateActivity() {
        guard let period = configuration.period else { return }
        let now = now()
        isActive = period.contains(now)
        boundaryTimer?.invalidate()
        let nextBoundary = now < period.lowerBound ? period.lowerBound : period.upperBound
        guard nextBoundary > now else { return }
        let timer = Timer(timeInterval: nextBoundary.timeIntervalSince(now), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.updateActivity() }
        }
        boundaryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

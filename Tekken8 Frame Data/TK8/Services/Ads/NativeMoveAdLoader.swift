import Combine
import GoogleMobileAds
import UIKit

@MainActor
final class NativeMoveAdLoader: NSObject, NativeAdLoaderDelegate, NativeAdDelegate {
    private let service: any BannerAdServing
    private let analytics: AnalyticsClient
    private let loadAd: (AdLoader) -> Void
    private var adLoaders: [Int: AdLoader] = [:]
    private var loaderPlacements: [ObjectIdentifier: Int] = [:]
    private var loadingPlacements = Set<Int>()
    private weak var controller: UIViewController?
    private var requestedPlacements = [Int]()
    private var stateSubscription: AnyCancellable?
    private var foregroundSubscription: AnyCancellable?
    private var adsAreAllowed = false
    private var requestGeneration = 0
    private var delivery = NativeMoveAdDelivery()

    private(set) var nativeAds: [Int: NativeAd] = [:] {
        didSet { onAdsChanged?() }
    }
    var onAdsChanged: (() -> Void)?

    init(service: any BannerAdServing, analytics: AnalyticsClient, loadAd: @escaping (AdLoader) -> Void = { $0.load(AdRequestFactory.make()) }) {
        self.service = service
        self.analytics = analytics
        self.loadAd = loadAd
        super.init()
        stateSubscription = service.statePublisher
            .sink { [weak self] enabled, consent in
                self?.updateAdState(enabled: enabled, consent: consent)
            }
        foregroundSubscription = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, let controller = self.controller,
                      controller.viewIfLoaded?.window != nil else { return }
                self.load(placements: self.requestedPlacements, from: controller)
            }
    }

    func load(placements: [Int], from controller: UIViewController) {
        guard let adUnitID = service.configuration.nativeAdUnitID else { return }
        self.controller = controller
        requestedPlacements = placements
        removeStalePlacements(keeping: Set(placements))
        for placement in placements where requestedPlacements.contains(placement) && nativeAds[placement] == nil && !loadingPlacements.contains(placement) {
            loadingPlacements.insert(placement)
            let generation = requestGeneration
            Task { [weak self, weak controller] in
                guard let self, let controller else { return }
                let canRequest = await self.service.prepare(from: controller)
                guard canRequest == .ready, self.adsAreAllowed,
                      self.requestGeneration == generation,
                      self.requestedPlacements.contains(placement),
                      controller.viewIfLoaded?.window != nil else {
                    self.removeLoadingPlacement(placement, generation: generation)
                    return
                }
                let loader = AdLoader(adUnitID: adUnitID, rootViewController: controller, adTypes: [.native], options: nil)
                loader.delegate = self
                self.adLoaders[placement] = loader
                self.loaderPlacements[ObjectIdentifier(loader)] = placement
                self.loadAd(loader)
            }
        }
    }

    func nativeAd(for placement: Int) -> NativeAd? { nativeAds[placement] }

    func recordAnchorDisplayed(at placement: Int) {
        guard adsAreAllowed, requestedPlacements.contains(placement),
              let outcome = delivery.anchorDisplayed(
                at: placement,
                isReady: nativeAds[placement] != nil,
                isLoading: loadingPlacements.contains(placement)
              ) else { return }
        analytics.log(.nativeMoveAdDelivery(outcome))
    }

    func reset() {
        finishDelivery(keeping: [])
        requestGeneration += 1
        requestedPlacements.removeAll()
        controller = nil
        nativeAds.values.forEach { $0.delegate = nil }
        nativeAds.removeAll()
        adLoaders.values.forEach { $0.delegate = nil }
        adLoaders.removeAll()
        loaderPlacements.removeAll()
        loadingPlacements.removeAll()
    }

    func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        guard let placement = loaderPlacements[ObjectIdentifier(adLoader)] else { return }
        removeLoader(for: placement)
        guard adsAreAllowed, controller?.viewIfLoaded?.window != nil else {
            nativeAd.delegate = nil
            return
        }
        nativeAd.delegate = self
        nativeAds[placement] = nativeAd
    }

    func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) {
        guard let placement = loaderPlacements[ObjectIdentifier(adLoader)] else { return }
        analytics.log(.nativeAdLoadFailed(placement: .moveList, code: (error as NSError).code))
        removeLoader(for: placement)
    }

    func nativeAdDidRecordImpression(_ nativeAd: NativeAd) {
        guard adsAreAllowed,
              nativeAds.values.contains(where: { $0 === nativeAd }) else { return }
        analytics.log(.nativeAdImpression(placement: .moveList))
    }

    private func removeLoader(for placement: Int) {
        if let loader = adLoaders.removeValue(forKey: placement) {
            loader.delegate = nil
            loaderPlacements.removeValue(forKey: ObjectIdentifier(loader))
        }
        loadingPlacements.remove(placement)
    }

    private func finishDelivery(keeping placements: Set<Int>) {
        let count = delivery.finish(keeping: placements, loaded: Set(nativeAds.keys))
        if count > 0 {
            analytics.log(.nativeMoveAdDelivery(.loadedUnreached, count: count))
        }
    }

    private func removeStalePlacements(keeping placements: Set<Int>) {
        finishDelivery(keeping: placements)
        let staleNativeAds = nativeAds.filter { !placements.contains($0.key) }
        staleNativeAds.values.forEach { $0.delegate = nil }
        if !staleNativeAds.isEmpty {
            nativeAds = nativeAds.filter { placements.contains($0.key) }
        }

        let staleLoaders = adLoaders.keys.filter { !placements.contains($0) }
        for placement in staleLoaders {
            removeLoader(for: placement)
        }
    }

    private func removeLoadingPlacement(_ placement: Int, generation: Int) {
        guard requestGeneration == generation else { return }
        loadingPlacements.remove(placement)
    }

    private func updateAdState(enabled: Bool, consent: Bool) {
        let allowed = enabled && consent
        if !enabled || (adsAreAllowed && !allowed) {
            delivery = NativeMoveAdDelivery()
            requestGeneration += 1
            nativeAds.values.forEach { $0.delegate = nil }
            nativeAds.removeAll()
            let placements = Array(adLoaders.keys)
            placements.forEach(removeLoader(for:))
            // Also clear tasks waiting for prepare(), which have no SDK loader yet.
            loadingPlacements.removeAll()
        }
        let changed = allowed != adsAreAllowed
        adsAreAllowed = allowed
        // When rights become known, prepare UMP even if consent is not yet known.
        guard enabled, changed || !consent,
              let controller, controller.viewIfLoaded?.window != nil else { return }
        load(placements: requestedPlacements, from: controller)
    }
}

struct NativeMoveAdDelivery {
    enum Outcome: String {
        case ready
        case pending
        case unavailable
        case loadedUnreached = "loaded_unreached"
    }

    private var reached = Set<Int>()

    mutating func anchorDisplayed(at placement: Int, isReady: Bool, isLoading: Bool) -> Outcome? {
        guard reached.insert(placement).inserted else { return nil }
        if isReady { return .ready }
        return isLoading ? .pending : .unavailable
    }

    mutating func finish(keeping placements: Set<Int>, loaded: Set<Int>) -> Int {
        let unreached = loaded.subtracting(placements).subtracting(reached).count
        reached.formIntersection(placements)
        return unreached
    }
}

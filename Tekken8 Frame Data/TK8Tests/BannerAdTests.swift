import Combine
import GoogleMobileAds
import UIKit
import XCTest
@testable import TK8

final class BannerAdConfigurationTests: XCTestCase {
    func testNativeMoveAdsUseTwentyMoveIntervalsAfterFourthMove() {
        XCTAssertEqual(MoveListViewController.nativeAdPlacements(moveCount: 3), [])
        XCTAssertEqual(MoveListViewController.nativeAdPlacements(moveCount: 4), [4])
        XCTAssertEqual(MoveListViewController.nativeAdPlacements(moveCount: 24), [4, 24])
        XCTAssertEqual(MoveListViewController.nativeAdPlacements(moveCount: 45), [4, 24, 44])
    }

    func testDebugNeverUsesProductionBannerID() {
        let configuration = makeConfiguration(debug: true, testing: false)
        XCTAssertEqual(configuration.adUnitID, BannerAdConfiguration.sampleBannerID)
        XCTAssertEqual(configuration.nativeAdUnitID, BannerAdConfiguration.sampleNativeID)
    }

    func testDebugWithRealAppIDStillUsesLocalTestAds() {
        let configuration = BannerAdConfiguration(
            isDebug: true,
            isTesting: false,
            appID: "ca-app-pub-1234567890123456~1234567890",
            bannerID: "ca-app-pub-1234567890123456/1234567890",
            nativeID: "ca-app-pub-1234567890123456/1234567890",
            localTestEnabled: true
        )

        XCTAssertTrue(configuration.usesLocalTestAds)
        XCTAssertEqual(configuration.adUnitID, BannerAdConfiguration.sampleBannerID)
        XCTAssertEqual(configuration.nativeAdUnitID, BannerAdConfiguration.sampleNativeID)
    }

    func testReleaseAndTestHostCannotUseLocalTestAds() {
        XCTAssertFalse(makeConfiguration(debug: false, testing: false).usesLocalTestAds)
        XCTAssertFalse(makeConfiguration(debug: true, testing: true).usesLocalTestAds)
    }

    func testTestHostNeverRequestsAds() {
        XCTAssertNil(makeConfiguration(debug: true, testing: true).adUnitID)
        XCTAssertNil(makeConfiguration(debug: false, testing: true).adUnitID)
    }

    func testReleaseRequiresRealAndWellFormedIDs() {
        let releaseConfiguration = makeConfiguration(debug: false, testing: false)
        XCTAssertNotNil(releaseConfiguration.adUnitID)
        XCTAssertTrue(releaseConfiguration.usesNativeMoveAds)
        for id in ["", "$(ADMOB_APP_ID)", BannerAdConfiguration.sampleAppID, "ca-app-pub-invalid"] {
            let configuration = BannerAdConfiguration(isDebug: false, isTesting: false, appID: id,
                bannerID: "ca-app-pub-1234567890123456/1234567890", nativeID: "ca-app-pub-1234567890123456/1234567890", localTestEnabled: false)
            XCTAssertNil(configuration.adUnitID)
        }
        let sample = BannerAdConfiguration(isDebug: false, isTesting: false,
            appID: "ca-app-pub-1234567890123456~1234567890",
            bannerID: BannerAdConfiguration.sampleBannerID, nativeID: BannerAdConfiguration.sampleNativeID, localTestEnabled: true)
        XCTAssertNil(sample.adUnitID)
        XCTAssertFalse(sample.usesNativeMoveAds)
    }

    func testEverySuppressionConditionPreventsLoading() {
        let allowed = BannerAdPolicy(enabled: true, visible: true, consentAllowsAds: true)
        XCTAssertTrue(allowed.canLoad)
        var policy = allowed
        policy.enabled = false
        XCTAssertFalse(policy.canLoad)
        policy = allowed; policy.visible = false
        XCTAssertFalse(policy.canLoad)
        policy = allowed; policy.keyboardVisible = true
        XCTAssertFalse(policy.canLoad)
        policy = allowed; policy.editing = true
        XCTAssertFalse(policy.canLoad)
        policy = allowed; policy.consentAllowsAds = false
        XCTAssertFalse(policy.canLoad)
    }

    func testMediationValidationUsesSeparateBannerAndDisablesNativeAndSampleBypass() {
        var configuration = makeConfiguration(debug: true, testing: false)
        configuration.mediationTestRequested = true
        configuration.mediationTestBannerID = "ca-app-pub-1234567890123456/9876543210"
        XCTAssertTrue(configuration.usesMediationTestAds)
        XCTAssertEqual(configuration.adUnitID, configuration.mediationTestBannerID)
        XCTAssertNil(configuration.nativeAdUnitID)
        XCTAssertFalse(configuration.usesLocalTestAds)
    }

    func testMediationValidationFailsClosedForMissingProductionSampleAndForeignPublisherIDs() {
        var configuration = makeConfiguration(debug: true, testing: false)
        configuration.mediationTestRequested = true
        for id in ["", "$(TEST_ID)", configuration.bannerID, BannerAdConfiguration.sampleBannerID,
                   "ca-app-pub-9999999999999999/9876543210"] {
            configuration.mediationTestBannerID = id
            XCTAssertFalse(configuration.usesMediationTestAds)
            XCTAssertNil(configuration.adUnitID)
            XCTAssertNil(configuration.nativeAdUnitID)
        }
    }

    func testReleaseAndXCTestCannotEnableMediationValidation() {
        for (debug, testing) in [(false, false), (true, true)] {
            var configuration = makeConfiguration(debug: debug, testing: testing)
            configuration.mediationTestRequested = true
            configuration.mediationTestBannerID = "ca-app-pub-1234567890123456/9876543210"
            XCTAssertFalse(configuration.usesMediationTestAds)
            if testing { XCTAssertNil(configuration.adUnitID) }
            else { XCTAssertEqual(configuration.adUnitID, configuration.bannerID) }
        }
    }

    func testAdEventContractContainsOnlyPlacementAndNumericFailure() {
        XCTAssertEqual(TK8AnalyticsEvent.bannerImpression(placement: .moveVideoDetail),
                       TK8AnalyticsEvent(name: "banner_ad_impression", parameters: [
                        "ad_placement": .string("move_video_detail"), "ad_format": .string("banner")]))
        XCTAssertEqual(TK8AnalyticsEvent.bannerLoadFailed(placement: .moveVideoDetail, code: 2),
                       TK8AnalyticsEvent(name: "banner_ad_load_failed", parameters: [
                        "ad_placement": .string("move_video_detail"), "ad_error_code": .integer(2)]))
        XCTAssertEqual(TK8AnalyticsEvent.bannerImpression(placement: .moveList),
                       TK8AnalyticsEvent(name: "banner_ad_impression", parameters: [
                        "ad_placement": .string("move_list"), "ad_format": .string("banner")]))
        XCTAssertEqual(TK8AnalyticsEvent.bannerLoadFailed(placement: .memoList, code: 2),
                       TK8AnalyticsEvent(name: "banner_ad_load_failed", parameters: [
                        "ad_placement": .string("memo_list"), "ad_error_code": .integer(2)]))
    }

    func testNativeAdEventContractContainsOnlyPlacementAndNumericFailure() {
        XCTAssertEqual(TK8AnalyticsEvent.nativeAdImpression(placement: .moveList),
                       TK8AnalyticsEvent(name: "native_ad_impression", parameters: [
                        "ad_placement": .string("move_list"), "ad_format": .string("native")]))
        XCTAssertEqual(TK8AnalyticsEvent.nativeAdLoadFailed(placement: .moveList, code: 2),
                       TK8AnalyticsEvent(name: "native_ad_load_failed", parameters: [
                        "ad_placement": .string("move_list"), "ad_error_code": .integer(2)]))
    }

    func testNativeMoveAdDeliveryRecordsFirstReachAndCountsOnlyUnreachedLoadedPlacements() {
        var delivery = NativeMoveAdDelivery()

        XCTAssertEqual(delivery.anchorDisplayed(at: 4, isReady: true, isLoading: false), .ready)
        XCTAssertEqual(delivery.anchorDisplayed(at: 24, isReady: false, isLoading: true), .pending)
        XCTAssertNil(delivery.anchorDisplayed(at: 24, isReady: true, isLoading: false))
        XCTAssertEqual(delivery.anchorDisplayed(at: 44, isReady: false, isLoading: false), .unavailable)
        XCTAssertEqual(delivery.finish(keeping: [4], loaded: [4, 24, 64, 84]), 2)
        XCTAssertNil(delivery.anchorDisplayed(at: 4, isReady: true, isLoading: false))
        XCTAssertEqual(delivery.anchorDisplayed(at: 24, isReady: true, isLoading: false), .ready)
        XCTAssertEqual(delivery.finish(keeping: [], loaded: [4, 24]), 0)
        XCTAssertEqual(delivery.anchorDisplayed(at: 4, isReady: true, isLoading: false), .ready)
    }

    func testNativeMoveAdDeliveryEventContainsOnlyPlacementOutcomeAndCount() {
        XCTAssertEqual(TK8AnalyticsEvent.nativeMoveAdDelivery(.loadedUnreached, count: 2),
                       TK8AnalyticsEvent(name: "native_move_ad_delivery", parameters: [
                        "ad_placement": .string("move_list"),
                        "delivery_outcome": .string("loaded_unreached"),
                        "placement_count": .integer(2)]))
    }

    private func makeConfiguration(debug: Bool, testing: Bool) -> BannerAdConfiguration {
        BannerAdConfiguration(isDebug: debug, isTesting: testing,
            appID: "ca-app-pub-1234567890123456~1234567890",
            bannerID: "ca-app-pub-1234567890123456/1234567890", nativeID: "ca-app-pub-1234567890123456/1234567890", localTestEnabled: false)
    }
}

@MainActor
final class BannerAdHostTests: XCTestCase {
    private var service: StubBannerService!
    private var controller: UIViewController!
    private var content: UIView!
    private var host: BannerAdHost!
    private var analytics: RecordingAnalyticsClient!
    private var requests: [BannerView] = []

    override func setUp() async throws {
        service = StubBannerService()
        controller = UIViewController()
        content = controller.view
        analytics = RecordingAnalyticsClient()
        host = BannerAdHost(service: service, placement: .moveList, analytics: analytics,
                            loadAd: { [weak self] in self?.requests.append($0) },
                            isApplicationActive: { true })
        host.install(in: controller)
        controller.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        controller.view.layoutIfNeeded()
    }

    override func tearDown() async throws {
        host.disappear()
        host = nil
        controller = nil
        content = nil
        requests = []
        service = nil
        analytics = nil
    }

    func testDeferredPermissionRetriesOnForegroundWithoutLeavingScreen() async {
        service.state.send((true, false))
        service.preparationResult = .deferred
        let deferred = expectation(description: "permission preparation deferred")
        service.onPrepare = { deferred.fulfill() }
        host.appear()
        await fulfillment(of: [deferred], timeout: 2)
        XCTAssertTrue(requests.isEmpty)
        let retry = expectation(description: "foreground retries preparation")
        service.onPrepare = { retry.fulfill() }
        service.preparationResult = .ready
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await fulfillment(of: [retry], timeout: 2)
        XCTAssertEqual(requests.count, 1)
    }

    func testRemoteOffCollapsesBannerAndIgnoresLateLoad() {
        host.appear()
        let banner = requests[0]
        host.bannerViewDidReceiveAd(banner)
        XCTAssertNotNil(banner.superview)

        service.state.send((false, true))
        host.bannerViewDidReceiveAd(banner)
        host.bannerViewDidRecordImpression(banner)
        XCTAssertNil(banner.superview)
        XCTAssertTrue(analytics.events.isEmpty)
    }

    func testEditingDestroysAdAndResumesWithNewRequest() {
        host.appear()
        let first = requests[0]
        host.setEditing(true)
        XCTAssertNil(first.superview)
        host.layout()
        XCTAssertEqual(requests.count, 1)
        host.setEditing(false)
        XCTAssertEqual(requests.count, 2)
        XCTAssertFalse(first === requests[1])
    }

    func testFailureHasNoBlankSpaceOrAutomaticRetryLoop() {
        host.appear()
        let banner = requests[0]
        host.bannerView(banner, didFailToReceiveAdWithError: NSError(domain: "test", code: 2))
        host.layout()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(content.frame.height, controller.view.bounds.height)
        XCTAssertEqual(analytics.events, [.bannerLoadFailed(placement: .moveList, code: 2)])
    }

    func testContentSpacingIsReservedOnlyForLoadedBanner() {
        host.disappear()
        host = BannerAdHost(service: service, placement: .moveVideoDetail, analytics: analytics, contentSpacing: 12,
                            loadAd: { [weak self] in self?.requests.append($0) }, isApplicationActive: { true })
        controller = UIViewController()
        content = controller.view
        host.install(in: controller)
        controller.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        controller.view.layoutIfNeeded()
        host.appear()
        let banner = requests.last!
        XCTAssertEqual(content.frame.height, 667)
        host.bannerViewDidReceiveAd(banner)
        controller.view.layoutIfNeeded()
        let bannerFrame = banner.convert(banner.bounds, to: controller.view)
        XCTAssertEqual(bannerFrame.minY - content.frame.maxY, 12, accuracy: 1)
        host.disappear()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height, 667)
    }

    func testLeavingScreenRejectsLateImpressionAndLoad() {
        host.appear()
        let banner = requests[0]
        host.disappear()
        host.bannerViewDidReceiveAd(banner)
        host.bannerViewDidRecordImpression(banner)
        XCTAssertNil(banner.superview)
        XCTAssertTrue(analytics.events.isEmpty)
    }

    func testOnlySDKImpressionRecordsExposureOncePerCreative() {
        host.appear()
        let banner = requests[0]
        host.bannerViewDidReceiveAd(banner)
        XCTAssertTrue(analytics.events.isEmpty)
        host.bannerViewDidRecordImpression(banner)
        host.bannerViewDidRecordImpression(banner)
        XCTAssertEqual(analytics.events.count, 1)
        host.bannerViewDidReceiveAd(banner) // SDK auto-refresh delivers another creative.
        host.bannerViewDidRecordImpression(banner)
        XCTAssertEqual(analytics.events.count, 2)
    }

    func testAccessoryReservesSpaceOnlyWithLoadedBannerAndCanCloseIndependently() {
        let accessory = installAccessory()
        host.appear()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height, 667, "No space reserved before a successful load")
        let banner = requests.last!
        host.bannerViewDidReceiveAd(banner)
        controller.view.layoutIfNeeded()
        let bannerFrame = banner.convert(banner.bounds, to: controller.view)
        let accessoryFrame = accessory.convert(accessory.bounds, to: controller.view)
        XCTAssertEqual(accessoryFrame.minY, content.frame.maxY, accuracy: 1)
        XCTAssertEqual(accessoryFrame.maxY, bannerFrame.minY, accuracy: 1)
        let withAccessory = content.frame.height
        accessory.isHidden = true
        accessory.superview?.layoutIfNeeded()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height - withAccessory, 56, accuracy: 1)
        XCTAssertNotNil(banner.superview, "Closing the notice must not destroy the banner")
        host.disappear()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height, 667)
    }

    func testAccessoryCollapsesOnFailureRemoteOffAndEditingAndReturnsOnRetry() {
        _ = installAccessory()
        host.appear()
        let failed = requests.last!
        host.bannerView(failed, didFailToReceiveAdWithError: NSError(domain: "test", code: 2))
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height, 667)
        host.disappear()
        host.appear()
        host.bannerViewDidReceiveAd(requests.last!)
        controller.view.layoutIfNeeded()
        XCTAssertLessThan(content.frame.height, 667 - 56)
        host.setEditing(true)
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height, 667)
        host.setEditing(false)
        host.bannerViewDidReceiveAd(requests.last!)
        controller.view.layoutIfNeeded()
        XCTAssertLessThan(content.frame.height, 667 - 56)
        service.state.send((false, true))
        controller.view.layoutIfNeeded()
        XCTAssertEqual(content.frame.height, 667)
    }

    private func installAccessory() -> UIView {
        host.disappear()
        let accessory = UIView()
        let accessoryHeight = accessory.heightAnchor.constraint(equalToConstant: 56)
        accessoryHeight.priority = .defaultHigh
        accessoryHeight.isActive = true
        host = BannerAdHost(service: service, placement: .characterList, analytics: analytics,
                            accessoryView: accessory,
                            loadAd: { [weak self] in self?.requests.append($0) }, isApplicationActive: { true })
        controller = UIViewController()
        content = controller.view
        host.install(in: controller)
        controller.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        controller.view.layoutIfNeeded()
        return accessory
    }
}

@MainActor
private final class StubBannerService: BannerAdServing {
    let state = CurrentValueSubject<(Bool, Bool), Never>((true, true))
    let configuration = BannerAdConfiguration(isDebug: true, isTesting: false,
        appID: BannerAdConfiguration.sampleAppID, bannerID: "", nativeID: "", localTestEnabled: true)
    var statePublisher: AnyPublisher<(Bool, Bool), Never> { state.eraseToAnyPublisher() }
    var preparationResult = AdPreparationResult.ready
    var onPrepare: (() -> Void)?
    func prepare(from controller: UIViewController) async -> AdPreparationResult {
        onPrepare?()
        if preparationResult == .ready { state.send((true, true)) }
        return preparationResult
    }
}

import Combine
import GoogleMobileAds
import UIKit
import XCTest
@testable import TK8

@MainActor
final class AdRemovalNoticeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var purchases: NoticePurchases!
    private let usPrice = AdRemovalProductPrice(displayPrice: "$2.29", storefront: .init(
        countryCode: "USA", amount: Decimal(string: "2.29")!,
        formatStyle: .currency(code: "USD").locale(Locale(identifier: "en_US"))))
    private let koreanPrice = AdRemovalProductPrice(displayPrice: "₩3,300", storefront: .init(
        countryCode: "KOR", amount: 3300,
        formatStyle: .currency(code: "KRW").locale(Locale(identifier: "ko_KR"))))

    override func setUp() async throws {
        suite = "AdRemovalNoticeTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        purchases = NoticePurchases()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        purchases = nil
    }

    private func makeViewModel() -> AdRemovalNoticeViewModel {
        AdRemovalNoticeViewModel(purchases: purchases,
            repository: DefaultAdRemovalNoticeRepository(manager: UserDefaultsManager(store: defaults)))
    }

    func testOnlyConfirmedNonPurchaseIsEligibleAndChangesAreImmediate() {
        let model = makeViewModel()
        XCTAssertNil(model.notice)
        for entitlement: AdRemovalEntitlement in [.unknown, .adFree, .checking] {
            purchases.subject.send(AdRemovalPurchaseState(entitlement: entitlement))
            XCTAssertNil(model.notice)
        }
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        XCTAssertEqual(model.notice, .general)
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .adFree))
        XCTAssertNil(model.notice)
    }

    func testViewingDoesNotConsumeButActionPersistsAcrossRecreation() {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        let model = makeViewModel()
        XCTAssertEqual(model.notice, .general)
        XCTAssertEqual(makeViewModel().notice, .general, "Merely creating/showing the notice must not consume it")
        model.consume()
        XCTAssertNil(model.notice)
        XCTAssertNil(makeViewModel().notice)
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .unknown))
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        XCTAssertNil(model.notice)
    }

    func testNoticeButtonsHaveSeparateActionsAndAccessibleTouchTargets() {
        var learned = 0
        var closed = 0
        let notice = AdRemovalNoticeView(onLearnMore: { learned += 1 }, onClose: { closed += 1 })
        notice.frame = CGRect(x: 0, y: 0, width: 320, height: 160)
        notice.layoutIfNeeded()
        let buttons = descendants(notice).compactMap { $0 as? UIButton }
        let learn = buttons.first { $0.accessibilityIdentifier == "ad_removal_notice_learn_more" }!
        let close = buttons.first { $0.accessibilityIdentifier == "ad_removal_notice_close" }!
        learn.sendActions(for: .touchUpInside)
        XCTAssertEqual(learned, 1)
        XCTAssertEqual(closed, 0)
        close.sendActions(for: .touchUpInside)
        XCTAssertEqual(closed, 1)
        for button in buttons {
            XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
            XCTAssertGreaterThanOrEqual(button.bounds.width, 44)
        }
        XCTAssertNotNil(close.accessibilityLabel)
    }

    func testLargestTextFitsNarrowNoticeWithoutOverlappingActions() {
        let parent = UIViewController()
        let child = UIViewController()
        parent.addChild(child)
        parent.view.addSubview(child.view)
        child.didMove(toParent: parent)
        child.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        child.overrideUserInterfaceStyle = .dark
        let notice = AdRemovalNoticeView(onLearnMore: {}, onClose: {})
        child.view.addSubview(notice)
        notice.frame = CGRect(x: 0, y: 0, width: 320, height: 500)
        notice.layoutIfNeeded()
        let size = notice.systemLayoutSizeFitting(CGSize(width: 320, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        notice.frame.size = size
        notice.layoutIfNeeded()
        XCTAssertLessThan(size.height, 400)
        let items = descendants(notice).filter { $0 is UILabel || $0 is UIButton }
        for item in items {
            let rect = item.convert(item.bounds, to: notice)
            XCTAssertGreaterThanOrEqual(rect.minX, -1)
            XCTAssertLessThanOrEqual(rect.maxX, 321)
            XCTAssertLessThanOrEqual(rect.maxY, size.height + 1)
        }
        let label = items.compactMap { $0 as? UILabel }.first { $0.accessibilityIdentifier == "ad_removal_notice_message" }!
        let learn = items.first { $0.accessibilityIdentifier == "ad_removal_notice_learn_more" }!
        XCTAssertFalse(label.convert(label.bounds, to: notice).intersects(learn.convert(learn.bounds, to: notice)))
    }

    func testRootLearnMoreConsumesNoticeAndPushesExistingPurchaseScreenOnlyOnce() {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        let model = makeViewModel()
        let root = makeRoot(model: model)
        let navigation = UINavigationController(rootViewController: root)
        root.loadViewIfNeeded()
        let learn = descendants(root.adRemovalNoticeView).first {
            $0.accessibilityIdentifier == "ad_removal_notice_learn_more"
        } as! UIButton
        learn.sendActions(for: .touchUpInside)
        XCTAssertTrue(navigation.topViewController is PurchaseNoticeViewController)
        XCTAssertNil(model.notice)
        XCTAssertTrue(root.adRemovalNoticeView.isHidden)
        XCTAssertNil(makeViewModel().notice)
        learn.sendActions(for: .touchUpInside)
        XCTAssertEqual(navigation.viewControllers.count, 2)
        navigation.popViewController(animated: false)
        XCTAssertTrue(root.adRemovalNoticeView.isHidden)
    }

    func testRootCloseConsumesWithoutNavigationAndPurchaseChangeHidesNotice() {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        let model = makeViewModel()
        let root = makeRoot(model: model)
        let navigation = UINavigationController(rootViewController: root)
        root.loadViewIfNeeded()
        XCTAssertFalse(root.adRemovalNoticeView.isHidden)
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .adFree))
        XCTAssertTrue(root.adRemovalNoticeView.isHidden)
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        let close = descendants(root.adRemovalNoticeView).first {
            $0.accessibilityIdentifier == "ad_removal_notice_close"
        } as! UIButton
        close.sendActions(for: .touchUpInside)
        XCTAssertTrue(root.adRemovalNoticeView.isHidden)
        XCTAssertNil(makeViewModel().notice)
        XCTAssertEqual(navigation.viewControllers.count, 1)
    }

    func testReturningUserSeesVerifiedPriceAboveLoadedBannerAfterDismissingGeneralNotice() async throws {
        let repository = DefaultAdRemovalNoticeRepository(manager: UserDefaultsManager(store: defaults))
        repository.consume()
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        let screen = try mountCharacterList(campaign: makeCampaign())
        defer { screen.window.isHidden = true }

        XCTAssertTrue(screen.root.adRemovalNoticeView.isHidden)
        let banner = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        await waitUntil { !notice.isHidden }
        let price = try element("ad_removal_notice_price", in: notice, as: UILabel.self)
        XCTAssertTrue(price.text?.contains("$2.29") == true)
        XCTAssertTrue(price.text?.contains("23%") == true)
        screen.root.view.layoutIfNeeded()
        XCTAssertEqual(notice.convert(notice.bounds, to: screen.root.view).maxY,
                       banner.convert(banner.bounds, to: screen.root.view).minY, accuracy: 1)
    }

    func testLearningMoreOpensExistingPurchaseScreenAndConsumesCampaignOnceItAppears() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = koreanPrice
        let campaign = makeCampaign()
        let screen = try mountCharacterList(campaign: campaign)
        defer { screen.window.isHidden = true }
        _ = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        await waitUntil { !notice.isHidden }
        let learn = try element("ad_removal_notice_learn_more", in: notice, as: UIButton.self)
        learn.sendActions(for: .touchUpInside)
        learn.sendActions(for: .touchUpInside)
        let navigation = try XCTUnwrap(screen.root.navigationController)
        let purchase = try XCTUnwrap(navigation.topViewController as? PurchaseNoticeViewController)
        XCTAssertEqual(navigation.viewControllers.count, 2)
        let comparison = try element("ad_removal_price_comparison", in: purchase.view, as: UILabel.self)
        let buy = try element("ad_removal_buy", in: purchase.view, as: UIButton.self)
        await waitUntil { !comparison.isHidden && buy.isEnabled }

        XCTAssertTrue(comparison.text?.contains("₩4,400") == true)
        XCTAssertTrue(comparison.text?.contains("₩3,300") == true)
        XCTAssertTrue(comparison.isAccessibilityElement)
        XCTAssertTrue(buy.configuration?.title?.contains("₩3,300") == true)
        XCTAssertFalse(try element("ad_removal_restore", in: purchase.view, as: UIButton.self).isHidden)
        XCTAssertFalse(try element("ad_removal_information", in: purchase.view, as: UIButton.self).isHidden)

        navigation.popViewController(animated: false)
        _ = try screen.receiveBanner()
        XCTAssertTrue(notice.isHidden)
        screen.window.isHidden = true
        try await assertCampaignStaysHiddenAfterRelaunch(campaign)
        XCTAssertFalse(DefaultAdRemovalNoticeRepository(manager: UserDefaultsManager(store: defaults)).isConsumed)
    }

    func testPriceRecheckHidesComparisonWhenPriceIsUnavailableOrHasChanged() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        let screen = try mountCharacterList(campaign: makeCampaign())
        defer { screen.window.isHidden = true }
        _ = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        await waitUntil { !notice.isHidden }
        purchases.productPrice = nil

        try element("ad_removal_notice_learn_more", in: notice, as: UIButton.self).sendActions(for: .touchUpInside)
        let purchase = try XCTUnwrap(screen.root.navigationController?.topViewController as? PurchaseNoticeViewController)
        let comparison = try element("ad_removal_price_comparison", in: purchase.view, as: UILabel.self)
        let buy = try element("ad_removal_buy", in: purchase.view, as: UIButton.self)
        let retry = try element("ad_removal_retry", in: purchase.view, as: UIButton.self)
        XCTAssertTrue(comparison.isHidden)
        XCTAssertFalse(buy.isEnabled)
        await waitUntil { !retry.isHidden }
        XCTAssertTrue(comparison.isHidden)

        purchases.productPrice = AdRemovalProductPrice(displayPrice: "$2.99", storefront: .init(
            countryCode: "USA", amount: Decimal(string: "2.99")!,
            formatStyle: try XCTUnwrap(usPrice.storefront?.formatStyle)))
        retry.sendActions(for: .touchUpInside)
        await waitUntil { buy.isEnabled }
        XCTAssertTrue(buy.configuration?.title?.contains("$2.99") == true)
        XCTAssertTrue(comparison.isHidden)
    }

    func testFailedNavigationLeavesPriceNoticeAvailable() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        let screen = try mountCharacterList(campaign: makeCampaign(),
            makeNavigation: { RejectingPurchaseNavigationController(rootViewController: $0) })
        defer { screen.window.isHidden = true }
        _ = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        await waitUntil { !notice.isHidden }

        try element("ad_removal_notice_learn_more", in: notice, as: UIButton.self).sendActions(for: .touchUpInside)
        XCTAssertTrue(screen.root.navigationController?.topViewController === screen.root)
        XCTAssertFalse(notice.isHidden)
    }

    func testSkippingAndClosingPriceNoticeAcrossVisitsAndCampaigns() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        let campaign = makeCampaign()
        let firstVisit = try mountCharacterList(campaign: campaign)
        defer { firstVisit.window.isHidden = true }
        _ = try firstVisit.receiveBanner()
        await waitUntil { !firstVisit.root.adRemovalNoticeView.isHidden }
        firstVisit.window.isHidden = true

        let secondVisit = try mountCharacterList(campaign: campaign)
        defer { secondVisit.window.isHidden = true }
        let banner = try secondVisit.receiveBanner()
        let notice = secondVisit.root.adRemovalNoticeView
        await waitUntil { !notice.isHidden }
        try element("ad_removal_notice_close", in: notice, as: UIButton.self).sendActions(for: .touchUpInside)
        XCTAssertTrue(notice.isHidden)
        XCTAssertNotNil(banner.superview)
        secondVisit.window.isHidden = true

        try await assertCampaignStaysHiddenAfterRelaunch(campaign)
        let nextCampaign = try mountCharacterList(campaign: makeCampaign(id: "second-price-drop"))
        defer { nextCampaign.window.isHidden = true }
        _ = try nextCampaign.receiveBanner()
        await waitUntil { !nextCampaign.root.adRemovalNoticeView.isHidden }
    }

    func testPriceNoticeWaitsForVerifiedRightsAndHidesWhenPurchaseIsConfirmedOrBannerCollapses() async throws {
        purchases.productPrice = usPrice
        let campaign = makeCampaign()
        let screen = try mountCharacterList(campaign: campaign)
        defer { screen.window.isHidden = true }
        let notice = screen.root.adRemovalNoticeView
        _ = try screen.receiveBanner()
        XCTAssertTrue(notice.isHidden)
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .unknown))
        XCTAssertTrue(notice.isHidden)

        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased, isCheckingEntitlement: true))
        XCTAssertTrue(notice.isHidden)
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        await waitUntil { !notice.isHidden }
        screen.root.bannerAdHost?.disappear()
        XCTAssertTrue(notice.isHidden)
        _ = try screen.receiveBanner()
        await waitUntil { !notice.isHidden }

        purchases.subject.send(AdRemovalPurchaseState(entitlement: .adFree))
        XCTAssertTrue(notice.isHidden)
        screen.window.isHidden = true
        let relaunched = try mountCharacterList(campaign: campaign)
        defer { relaunched.window.isHidden = true }
        _ = try relaunched.receiveBanner()
        XCTAssertTrue(relaunched.root.adRemovalNoticeView.isHidden)
    }

    func testCampaignRequiresOnboardingFromAnEarlierLaunchAndStopsAtEndDate() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        let start = Date()
        let end = start.addingTimeInterval(600)
        var now = start.addingTimeInterval(-1)
        let campaign = makeCampaign(startsAt: start, endsAt: end, now: { now })
        let screen = try mountCharacterList(campaign: campaign)
        defer { screen.window.isHidden = true }
        _ = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        let price = try element("ad_removal_notice_price", in: notice, as: UILabel.self)
        XCTAssertFalse(notice.isHidden)
        XCTAssertTrue(price.isHidden)
        now = start
        NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        await waitUntil { !notice.isHidden && !price.isHidden }

        let firstLaunch = try mountCharacterList(campaign: campaign, hasCompletedOnboardingBeforeLaunch: false)
        defer { firstLaunch.window.isHidden = true }
        _ = try firstLaunch.receiveBanner()
        XCTAssertFalse(firstLaunch.root.adRemovalNoticeView.isHidden)
        XCTAssertTrue(try element("ad_removal_notice_price", in: firstLaunch.root.adRemovalNoticeView, as: UILabel.self).isHidden)

        now = end
        NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        XCTAssertFalse(notice.isHidden)
        XCTAssertTrue(price.isHidden)
    }

    func testPriceNoticeWaitsUntilOnboardingAndAdConsentSheetsDismiss() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        defaults.set(1, forKey: "onboarding_shown_version")
        let consent = UIViewController()
        let banners = NoticeBannerService(hasConsent: false) { controller in
            controller.present(consent, animated: false)
        }
        let screen = try mountCharacterList(campaign: makeCampaign(), showOnboarding: true, bannerService: banners)
        defer { screen.window.isHidden = true }
        let root = screen.root
        await waitUntil { root.presentedViewController is OnboardingViewController }
        let onboarding = try XCTUnwrap(root.presentedViewController as? OnboardingViewController)
        XCTAssertTrue(root.adRemovalNoticeView.isHidden)
        try element("onboarding_done", in: onboarding.view, as: UIButton.self).sendActions(for: .touchUpInside)

        await waitUntil { root.presentedViewController === consent }
        XCTAssertTrue(root.adRemovalNoticeView.isHidden)
        root.dismiss(animated: false)
        await waitUntil { root.presentedViewController == nil }
        banners.completeConsent()
        _ = try screen.receiveBanner()
        await waitUntil { !root.adRemovalNoticeView.isHidden }
    }

    func testNoticeRequiresMatchingStorefrontCurrencyAndNumericPrice() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = usPrice
        let screen = try mountCharacterList(campaign: makeCampaign())
        defer { screen.window.isHidden = true }
        _ = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        await waitUntil { !notice.isHidden }

        let format = try XCTUnwrap(usPrice.storefront?.formatStyle)
        let amount = Decimal(string: "2.29")!
        let mismatches: [AdRemovalProductPrice] = [
            .init(displayPrice: "$2.29"),
            .init(displayPrice: "$2.29", storefront: .init(countryCode: "USA", amount: amount, formatStyle: .currency(code: "CAD"))),
            .init(displayPrice: "$2.99", storefront: .init(countryCode: "USA", amount: Decimal(string: "2.99")!, formatStyle: format))
        ]
        for mismatch in mismatches {
            var state = purchases.state
            state.product = .available(mismatch)
            purchases.subject.send(state)
            XCTAssertTrue(notice.isHidden)
            state.product = .available(usPrice)
            purchases.subject.send(state)
            XCTAssertFalse(notice.isHidden)
        }
    }

    func testUnsupportedStorefrontKeepsGeneralNoticeDuringCampaign() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = .init(displayPrice: "CA$3.99", storefront: .init(
            countryCode: "CAN", amount: Decimal(string: "3.99")!, formatStyle: .currency(code: "CAD")
        ))
        let screen = try mountCharacterList(campaign: makeCampaign())
        defer { screen.window.isHidden = true }
        _ = try screen.receiveBanner()
        let notice = screen.root.adRemovalNoticeView
        let price = try element("ad_removal_notice_price", in: notice, as: UILabel.self)
        let close = try element("ad_removal_notice_close", in: notice, as: UIButton.self)

        await waitUntil { !notice.isHidden }
        XCTAssertTrue(price.isHidden)
        close.sendActions(for: .touchUpInside)
        XCTAssertTrue(notice.isHidden)

        var state = purchases.state
        state.product = .available(usPrice)
        purchases.subject.send(state)
        XCTAssertFalse(notice.isHidden)
        XCTAssertFalse(price.isHidden)
    }

    func testPriceNoticeFitsSmallScreenAndProvidesAccessibleActionsInBothThemes() async throws {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        purchases.productPrice = koreanPrice
        for style: UIUserInterfaceStyle in [.light, .dark] {
            let screen = try mountCharacterList(campaign: makeCampaign(), smallWindow: true)
            defer { screen.window.isHidden = true }
            let root = screen.root
            root.overrideUserInterfaceStyle = style
            root.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            let banner = try screen.receiveBanner()
            let notice = root.adRemovalNoticeView
            await waitUntil { !notice.isHidden }
            root.view.layoutIfNeeded()
            XCTAssertEqual(root.view.bounds.width, 320, accuracy: 1)
            let noticeFrame = notice.convert(notice.bounds, to: root.view)
            let bannerFrame = banner.convert(banner.bounds, to: root.view)
            XCTAssertEqual(noticeFrame.maxY, bannerFrame.minY, accuracy: 1)
            XCTAssertLessThanOrEqual(bannerFrame.maxY, root.view.bounds.maxY + 1)
            let benefit = try element("ad_removal_notice_message", in: notice, as: UILabel.self)
            let price = try element("ad_removal_notice_price", in: notice, as: UILabel.self)
            XCTAssertTrue(price.text?.contains("₩3,300") == true)
            XCTAssertTrue(price.text?.contains("25%") == true)
            XCTAssertTrue(benefit.isAccessibilityElement)
            XCTAssertTrue(price.isAccessibilityElement)
            XCTAssertGreaterThan(benefit.font.pointSize, 30)
            for label in [benefit, price] {
                let required = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                XCTAssertLessThanOrEqual(required.height, label.bounds.height + 1, label.text ?? "")
            }
            let collection = try XCTUnwrap(descendants(root.view).compactMap { $0 as? UICollectionView }.first)
            XCTAssertGreaterThanOrEqual(collection.bounds.height, 44)
            let learn = try element("ad_removal_notice_learn_more", in: notice, as: UIButton.self)
            let close = try element("ad_removal_notice_close", in: notice, as: UIButton.self)
            for button in [learn, close] {
                XCTAssertGreaterThanOrEqual(button.bounds.width, 44)
                XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
                XCTAssertTrue(button.accessibilityTraits.contains(.button))
            }
            XCTAssertFalse(learn.convert(learn.bounds, to: notice).intersects(close.convert(close.bounds, to: notice)))
            XCTAssertEqual(close.accessibilityLabel, "Close ad removal price notice".localized())
            let image = UIGraphicsImageRenderer(bounds: root.view.bounds).image { _ in
                root.view.drawHierarchy(in: root.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "ad-removal-price-notice-\(style.rawValue)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testRealNoticeAndBannerFitSmallScreenInBothThemesAndCloseWithoutRemovingBanner() async {
        purchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        for (style, category): (UIUserInterfaceStyle, UIContentSizeCategory) in [
            (.light, .large), (.dark, .accessibilityExtraExtraExtraLarge)
        ] {
            defaults.removePersistentDomain(forName: suite)
            OnboardingManager.markAsShown(defaults: defaults)
            let root = makeRoot(model: makeViewModel())
            root.overrideUserInterfaceStyle = style
            root.traitOverrides.preferredContentSizeCategory = category
            var requested: BannerView?
            let host = BannerAdHost(service: NoticeBannerService(), placement: .characterList,
                analytics: NoOpAnalyticsClient(), accessoryView: root.adRemovalNoticeView,
                loadAd: { requested = $0 }, isApplicationActive: { true })
            root.bannerAdHost = host
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
            window.rootViewController = root
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            await Task.yield()
            root.view.layoutIfNeeded()
            host.appear()
            guard let banner = requested else { XCTFail("Expected banner request"); return }
            host.bannerViewDidReceiveAd(banner)
            root.view.layoutIfNeeded()
            root.view.setNeedsLayout()
            root.view.layoutIfNeeded()
            let notice = root.adRemovalNoticeView
            let noticeFrame = notice.convert(notice.bounds, to: root.view)
            let bannerFrame = banner.convert(banner.bounds, to: root.view)
            let collection = descendants(root.view).compactMap { $0 as? UICollectionView }.first!
            let contentFrame = collection.convert(collection.bounds, to: root.view)
            XCTAssertGreaterThan(contentFrame.height, 100)
            XCTAssertEqual(contentFrame.maxY, noticeFrame.minY, accuracy: 1)
            XCTAssertEqual(noticeFrame.maxY, bannerFrame.minY, accuracy: 1)
            XCTAssertLessThanOrEqual(bannerFrame.maxY, root.view.bounds.maxY)
            XCTAssertFalse(notice.isHidden)
            let message = descendants(notice).first { $0.accessibilityIdentifier == "ad_removal_notice_message" } as! UILabel
            if category.isAccessibilityCategory {
                XCTAssertGreaterThan(message.font.pointSize, 30, "The snapshot must exercise actual large text")
            }
            let image = UIGraphicsImageRenderer(bounds: root.view.bounds).image { _ in
                root.view.drawHierarchy(in: root.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "ad-removal-notice-\(style.rawValue)-\(category.rawValue)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let close = descendants(notice).first { $0.accessibilityIdentifier == "ad_removal_notice_close" } as! UIButton
            close.sendActions(for: .touchUpInside)
            notice.superview?.layoutIfNeeded()
            root.view.setNeedsLayout()
            root.view.layoutIfNeeded()
            let expanded = collection.convert(collection.bounds, to: root.view)
            XCTAssertEqual(expanded.height - contentFrame.height, noticeFrame.height, accuracy: 1)
            XCTAssertNotNil(banner.superview)
            host.disappear()
        }
    }

    private func makeRoot(model: AdRemovalNoticeViewModel,
                          makePurchaseNotice: ((AdRemovalNoticeViewModel.Notice) -> PurchaseNoticeViewController)? = nil) -> CharacterListViewController {
        CharacterListViewController(characterListViewModel: NoticeCharacters(),
            container: DIContainer(analytics: NoOpAnalyticsClient()),
            preference: CharacterLayoutPreference(manager: UserDefaultsManager(store: defaults)),
            analytics: NoOpAnalyticsClient(), onboardingDefaults: defaults, adRemovalNoticeViewModel: model,
            makePurchaseNotice: makePurchaseNotice)
    }

    private func makeCampaign(id: String = "price-drop", startsAt: Date = .distantPast,
                              endsAt: Date = .distantFuture, now: @escaping () -> Date = Date.init) -> AdRemovalPriceCampaign {
        AdRemovalPriceCampaign(configuration: .init(id: id, enabled: true, startsAt: startsAt, endsAt: endsAt, storefronts: [
            "KOR": .init(currencyCode: "KRW", previous: 4400, current: 3300),
            "USA": .init(currencyCode: "USD", previous: Decimal(string: "2.99")!, current: Decimal(string: "2.29")!)
        ]), now: now)
    }

    private func assertCampaignStaysHiddenAfterRelaunch(_ campaign: AdRemovalPriceCampaign,
                                                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let relaunchedPurchases = NoticePurchases()
        relaunchedPurchases.subject.send(AdRemovalPurchaseState(entitlement: .notPurchased))
        relaunchedPurchases.productPrice = purchases.productPrice
        let priceLoaded = expectation(description: "relaunched screen checks its campaign price")
        relaunchedPurchases.onProductLoaded = { priceLoaded.fulfill() }
        let relaunched = try mountCharacterList(campaign: campaign, purchaseService: relaunchedPurchases)
        defer { relaunched.window.isHidden = true }
        _ = try relaunched.receiveBanner()

        // The mock and the view model finish applying the price on the main actor before this test resumes.
        await fulfillment(of: [priceLoaded], timeout: 2)
        XCTAssertTrue(relaunched.root.adRemovalNoticeView.isHidden, file: file, line: line)
    }

    private func mountCharacterList(campaign: AdRemovalPriceCampaign, hasCompletedOnboardingBeforeLaunch: Bool = true,
                                    smallWindow: Bool = false, showOnboarding: Bool = false,
                                    bannerService: NoticeBannerService? = nil,
                                    purchaseService: NoticePurchases? = nil,
                                    makeNavigation: (UIViewController) -> UINavigationController = UINavigationController.init(rootViewController:)
    ) throws -> (root: CharacterListViewController, window: UIWindow, receiveBanner: () throws -> BannerView) {
        if !showOnboarding { OnboardingManager.markAsShown(defaults: defaults) }
        let purchases = try XCTUnwrap(purchaseService ?? purchases)
        let repository = DefaultAdRemovalNoticeRepository(manager: UserDefaultsManager(store: defaults))
        let model = AdRemovalNoticeViewModel(purchases: purchases, repository: repository,
            priceCampaign: campaign, hasCompletedOnboardingBeforeLaunch: hasCompletedOnboardingBeforeLaunch)
        let root = makeRoot(model: model, makePurchaseNotice: { notice in
            let priceCampaign: AdRemovalPriceCampaign? = if case .priceReduction = notice { campaign } else { nil }
            return PurchaseNoticeViewController(viewModel: SettingsPurchaseViewModel(purchases: purchases, priceCampaign: priceCampaign)) { _ in }
        })
        var requested: BannerView?
        let host = BannerAdHost(service: bannerService ?? NoticeBannerService(), placement: .characterList, analytics: NoOpAnalyticsClient(),
            accessoryView: root.adRemovalNoticeView, onVisibilityChange: { [weak root] in root?.setAdRemovalBannerVisible($0) },
            loadAd: { requested = $0 }, isApplicationActive: { true })
        root.bannerAdHost = host
        let window: UIWindow
        if smallWindow {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        } else {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
        }
        let navigation = makeNavigation(root)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.view.layoutIfNeeded()
        return (root, window, {
            root.view.layoutIfNeeded()
            host.appear()
            let banner = try XCTUnwrap(requested)
            host.bannerViewDidReceiveAd(banner)
            root.view.layoutIfNeeded()
            return banner
        })
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func element<T: UIView>(_ identifier: String, in view: UIView, as type: T.Type,
                                    file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(descendants(view).first { $0.accessibilityIdentifier == identifier } as? T,
                      identifier, file: file, line: line)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}

@MainActor
private final class RejectingPurchaseNavigationController: UINavigationController {
    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        guard !(viewController is PurchaseNoticeViewController) else { return }
        super.pushViewController(viewController, animated: animated)
    }
}

@MainActor
private final class NoticePurchases: AdRemovalPurchasing {
    let subject = CurrentValueSubject<AdRemovalPurchaseState, Never>(AdRemovalPurchaseState())
    var productPrice: AdRemovalProductPrice?
    var onProductLoaded: (() -> Void)?
    var state: AdRemovalPurchaseState { subject.value }
    var statePublisher: AnyPublisher<AdRemovalPurchaseState, Never> { subject.eraseToAnyPublisher() }
    func refresh() async {}
    func loadProduct() async {
        var state = subject.value
        state.product = productPrice.map(AdRemovalPurchaseState.ProductStatus.available) ?? .unavailable
        subject.send(state)
        onProductLoaded?()
    }
    func purchase() async -> AdRemovalActionResult { .cancelled }
    func restore() async -> AdRemovalActionResult { .noPurchases }
}

@MainActor
private final class NoticeCharacters: CharacterFetchable, CharacterSelectable {
    var filteredCharacters: [Character] = []
    var characterImages: [String: UIImage] = [:]
    var filteredCharactersPublisher: AnyPublisher<[Character], Never> { Just([]).eraseToAnyPublisher() }
    var characterImagesPublisher: AnyPublisher<[String: UIImage], Never> { Just([:]).eraseToAnyPublisher() }
    func fetchCharacters() {}
    func filter(by keyword: String) {}
    func resetFilter() {}
    func loadImage(for character: Character) {}
    func image(for key: String) -> UIImage? { nil }
}

@MainActor
private final class NoticeBannerService: BannerAdServing {
    let configuration = BannerAdConfiguration(isDebug: true, isTesting: false,
        appID: BannerAdConfiguration.sampleAppID, bannerID: "", nativeID: "", localTestEnabled: true)
    private let state: CurrentValueSubject<(Bool, Bool), Never>
    private let showConsent: ((UIViewController) -> Void)?

    init(hasConsent: Bool = true, showConsent: ((UIViewController) -> Void)? = nil) {
        state = CurrentValueSubject((true, hasConsent))
        self.showConsent = showConsent
    }

    var statePublisher: AnyPublisher<(Bool, Bool), Never> { state.eraseToAnyPublisher() }

    func prepare(from controller: UIViewController) async -> AdPreparationResult {
        guard !state.value.1 else { return .ready }
        showConsent?(controller)
        return .deferred
    }

    func completeConsent() { state.send((true, true)) }
}

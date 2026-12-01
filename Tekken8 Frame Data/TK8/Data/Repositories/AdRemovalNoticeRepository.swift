import Foundation

protocol AdRemovalNoticeRepository {
    var isConsumed: Bool { get }
    func consume()
    func isCampaignConsumed(_ id: String) -> Bool
    func consumeCampaign(_ id: String)
}

/// 안내 처리 여부만 저장한다. 구매 권한은 StoreKit이 소유한다.
final class DefaultAdRemovalNoticeRepository: AdRemovalNoticeRepository {
    private let manager: any UserDefaultsManageable
    private static let key = "ad_removal_notice_consumed"
    private static let campaignKeyPrefix = "ad_removal_price_notice_consumed."

    init(manager: any UserDefaultsManageable) {
        self.manager = manager
    }

    var isConsumed: Bool {
        (try? manager.fetch(Bool.self, forKey: Self.key)) ?? false
    }

    func consume() {
        try? manager.update(true, forKey: Self.key)
    }

    func isCampaignConsumed(_ id: String) -> Bool {
        (try? manager.fetch(Bool.self, forKey: Self.campaignKeyPrefix + id)) ?? false
    }

    func consumeCampaign(_ id: String) {
        try? manager.update(true, forKey: Self.campaignKeyPrefix + id)
    }
}

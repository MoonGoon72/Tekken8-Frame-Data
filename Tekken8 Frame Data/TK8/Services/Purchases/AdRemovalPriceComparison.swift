import Foundation

struct AdRemovalCampaignPrices: Decodable {
    let currencyCode: String
    let previous: Decimal
    let current: Decimal
}

struct AdRemovalPriceComparison: Equatable {
    let campaignID: String
    let previousDisplayPrice: String
    let currentDisplayPrice: String
    let percentLower: Int

    init?(campaignID: String, prices: AdRemovalCampaignPrices, product: AdRemovalProductPrice) {
        guard !product.displayPrice.isEmpty, let storefront = product.storefront,
              prices.currencyCode == storefront.formatStyle.currencyCode,
              prices.current > 0, prices.current < prices.previous,
              prices.current == storefront.amount else { return nil }

        var percent = (prices.previous - prices.current) / prices.previous * 100
        var roundedPercent = Decimal()
        NSDecimalRound(&roundedPercent, &percent, 0, .plain)
        self.campaignID = campaignID
        previousDisplayPrice = prices.previous.formatted(storefront.formatStyle)
        currentDisplayPrice = product.displayPrice
        percentLower = NSDecimalNumber(decimal: roundedPercent).intValue
    }
}

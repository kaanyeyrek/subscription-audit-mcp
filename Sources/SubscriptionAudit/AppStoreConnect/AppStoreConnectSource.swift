import Foundation

public struct AppStoreConnectSource: Sendable {
    private let client: AppStoreConnectClient
    private let today: String

    public init(transport: any APITransport, credentials: AppStoreConnectCredentials?, today: Date = Date()) {
        self.client = AppStoreConnectClient(
            transport: transport,
            tokenProvider: credentials.map { AppStoreConnectTokenProvider(credentials: $0) }
        )
        self.today = DateText.day(today)
    }

    public func load(appID: String, territory: String) async throws -> Catalog {
        guard !appID.isEmpty, appID.allSatisfy(\.isNumber) else {
            throw AuditError.invalidArgument("the App Store Connect app id must be the numeric Apple ID, such as 1234567890")
        }
        let territory = territory.uppercased()
        guard territory.count == 3, territory.allSatisfy(\.isLetter) else {
            throw AuditError.invalidArgument("the territory must be a three-letter code, such as USA")
        }
        var products: [CatalogProduct] = []
        var groups: [SubscriptionGroupInfo] = []

        let groupList = try await client.collection("/v1/apps/\(appID)/subscriptionGroups", query: [("limit", "200")])
        for group in groupList.data {
            let groupName = group.string("referenceName") ?? group.id
            let localizations = try await client.collection(
                "/v1/subscriptionGroups/\(group.id)/subscriptionGroupLocalizations",
                query: [("limit", "200")]
            )
            groups.append(SubscriptionGroupInfo(
                id: group.id,
                referenceName: groupName,
                localizations: localizations.data.map {
                    GroupLocalization(locale: $0.string("locale") ?? "", name: $0.string("name"), customAppName: $0.string("customAppName"), state: $0.string("state"))
                }
            ))
            let subscriptions = try await client.collection("/v1/subscriptionGroups/\(group.id)/subscriptions", query: [("limit", "200")])
            let client = self.client
            let today = self.today
            let loaded = try await concurrentMap(subscriptions.data, limit: 4) { subscription in
                try await Self.subscription(subscription, groupID: group.id, groupName: groupName, territory: territory, today: today, client: client)
            }
            products += loaded
        }

        let inAppPurchases = try await client.collection("/v1/apps/\(appID)/inAppPurchasesV2", query: [("limit", "200")])
        let client = self.client
        let today = self.today
        products += try await concurrentMap(inAppPurchases.data, limit: 4) { purchase in
            try await Self.inAppPurchase(purchase, territory: territory, today: today, client: client)
        }

        return Catalog(
            source: .appStoreConnect,
            label: "app \(appID)",
            storefront: territory,
            products: products.sorted { $0.productID < $1.productID },
            groups: groups
        )
    }

    private static func subscription(
        _ resource: JSONAPIResource,
        groupID: String,
        groupName: String,
        territory: String,
        today: String,
        client: AppStoreConnectClient
    ) async throws -> CatalogProduct {
        let localizations = try await client.collection("/v1/subscriptions/\(resource.id)/subscriptionLocalizations", query: [("limit", "200")])
        let offers = try await client.collection("/v1/subscriptions/\(resource.id)/introductoryOffers", query: [
            ("filter[territory]", territory),
            ("include", "subscriptionPricePoint,territory"),
            ("limit", "200")
        ])
        let prices = try await client.collection("/v1/subscriptions/\(resource.id)/prices", query: [
            ("filter[territory]", territory),
            ("include", "subscriptionPricePoint,territory"),
            ("limit", "200")
        ])

        let offer = offers.data
            .filter { $0.string("targetSubscriptionPlanType") != "MONTHLY" }
            .filter { DateText.isActive(start: $0.string("startDate"), end: $0.string("endDate"), today: today, endInclusive: true) }
            .first
        var introductoryOffer: IntroductoryOffer?
        if let offer, let mode = offerMode(offer.string("offerMode")),
           let period = offer.string("duration").flatMap(SubscriptionPeriod.init(appStoreConnect:)) {
            let count = offer.attributes["numberOfPeriods"]?.intValue ?? 1
            guard IntroductoryOffer.periodCounts.contains(count) else {
                throw AuditError.invalidResponse(
                    source: .appStoreConnect,
                    path: "/v1/subscriptions/\(resource.id)/introductoryOffers",
                    reason: "numberOfPeriods is \(count); it must be \(IntroductoryOffer.periodCounts.lowerBound) to \(IntroductoryOffer.periodCounts.upperBound)"
                )
            }
            let price = mode == .freeTrial ? nil : offers.resolve(offer.relationship("subscriptionPricePoint"))?.string("customerPrice")
            introductoryOffer = IntroductoryOffer(mode: mode, period: period, numberOfPeriods: count, price: price)
        }

        let current = prices.data
            .filter { $0.string("planType") != "MONTHLY" }
            .filter { DateText.isActive(start: $0.string("startDate"), end: nil, today: today, endInclusive: false) }
            .max { ($0.string("startDate") ?? "") < ($1.string("startDate") ?? "") }
        let price = current.flatMap { record -> ProductPrice? in
            guard let amount = prices.resolve(record.relationship("subscriptionPricePoint"))?.string("customerPrice") else {
                return nil
            }
            let currency = prices.resolve(record.relationship("territory"))?.string("currency")
            return ProductPrice(amount: amount, currency: currency, territory: territory)
        }

        return CatalogProduct(
            productID: resource.string("productId") ?? resource.id,
            referenceName: resource.string("name"),
            kind: .autoRenewable,
            groupName: groupName,
            groupID: groupID,
            groupLevel: resource.attributes["groupLevel"]?.intValue,
            period: resource.string("subscriptionPeriod").flatMap(SubscriptionPeriod.init(appStoreConnect:)),
            introductoryOffer: introductoryOffer,
            price: price,
            localizations: localizations.data.map(localization),
            state: resource.string("state"),
            familyShareable: resource.attributes["familySharable"]?.boolValue,
            sourceID: resource.id
        )
    }

    private static func inAppPurchase(
        _ resource: JSONAPIResource,
        territory: String,
        today: String,
        client: AppStoreConnectClient
    ) async throws -> CatalogProduct {
        let localizations = try await client.collection("/v2/inAppPurchases/\(resource.id)/inAppPurchaseLocalizations", query: [("limit", "200")])
        var price: ProductPrice?
        if let schedule = try await client.single("/v2/inAppPurchases/\(resource.id)/iapPriceSchedule").data {
            for kind in ["manualPrices", "automaticPrices"] where price == nil {
                let prices = try await client.collection("/v1/inAppPurchasePriceSchedules/\(schedule.id)/\(kind)", query: [
                    ("filter[territory]", territory),
                    ("include", "inAppPurchasePricePoint,territory"),
                    ("limit", "200")
                ])
                let current = prices.data
                    .filter { DateText.isActive(start: $0.string("startDate"), end: $0.string("endDate"), today: today, endInclusive: false) }
                    .max { ($0.string("startDate") ?? "") < ($1.string("startDate") ?? "") }
                if let current, let amount = prices.resolve(current.relationship("inAppPurchasePricePoint"))?.string("customerPrice") {
                    price = ProductPrice(amount: amount, currency: prices.resolve(current.relationship("territory"))?.string("currency"), territory: territory)
                }
            }
        }
        let kind: ProductKind? = switch resource.string("inAppPurchaseType") {
        case "CONSUMABLE": .consumable
        case "NON_CONSUMABLE": .nonConsumable
        case "NON_RENEWING_SUBSCRIPTION": .nonRenewing
        default: nil
        }
        return CatalogProduct(
            productID: resource.string("productId") ?? resource.id,
            referenceName: resource.string("name"),
            kind: kind,
            price: price,
            localizations: localizations.data.map(localization),
            state: resource.string("state"),
            familyShareable: resource.attributes["familySharable"]?.boolValue,
            sourceID: resource.id
        )
    }

    private static func localization(_ resource: JSONAPIResource) -> ProductLocalization {
        ProductLocalization(
            locale: resource.string("locale") ?? "",
            name: resource.string("name"),
            description: resource.string("description"),
            state: resource.string("state")
        )
    }

    private static func offerMode(_ value: String?) -> OfferMode? {
        switch value {
        case "FREE_TRIAL": .freeTrial
        case "PAY_AS_YOU_GO": .payAsYouGo
        case "PAY_UP_FRONT": .payUpFront
        default: nil
        }
    }
}

enum DateText {
    static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func isActive(start: String?, end: String?, today: String, endInclusive: Bool) -> Bool {
        if let start, start > today {
            return false
        }
        if let end {
            return endInclusive ? end >= today : end > today
        }
        return true
    }
}

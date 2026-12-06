import Foundation

public enum AuditSource: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case appStoreConnect = "app_store_connect"
    case storeKit = "storekit"
    case revenueCat = "revenuecat"

    public var displayName: String {
        switch self {
        case .appStoreConnect: "App Store Connect"
        case .storeKit: ".storekit"
        case .revenueCat: "RevenueCat"
        }
    }

    public static func < (lhs: AuditSource, rhs: AuditSource) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

public enum ProductKind: String, Sendable, Hashable, Codable, CaseIterable {
    case autoRenewable = "auto_renewable"
    case nonRenewing = "non_renewing"
    case consumable
    case nonConsumable = "non_consumable"

    public var displayName: String {
        switch self {
        case .autoRenewable: "auto-renewable subscription"
        case .nonRenewing: "non-renewing subscription"
        case .consumable: "consumable"
        case .nonConsumable: "non-consumable"
        }
    }
}

public enum OfferMode: String, Sendable, Hashable, Codable {
    case freeTrial = "free_trial"
    case payAsYouGo = "pay_as_you_go"
    case payUpFront = "pay_up_front"

    public var displayName: String {
        switch self {
        case .freeTrial: "free trial"
        case .payAsYouGo: "pay as you go"
        case .payUpFront: "pay up front"
        }
    }
}

public struct IntroductoryOffer: Sendable, Hashable, Codable, CustomStringConvertible {
    public static let periodCounts = 1...120

    public var mode: OfferMode
    public var period: SubscriptionPeriod
    public var numberOfPeriods: Int
    public var price: String?

    public init(mode: OfferMode, period: SubscriptionPeriod, numberOfPeriods: Int = 1, price: String? = nil) {
        self.mode = mode
        self.period = period
        self.numberOfPeriods = numberOfPeriods
        self.price = price
    }

    public var totalDuration: SubscriptionPeriod {
        period.multiplied(by: max(numberOfPeriods, 1))
    }

    public var description: String {
        switch mode {
        case .freeTrial:
            "free trial \(totalDuration)"
        case .payAsYouGo:
            "pay as you go \(numberOfPeriods) x \(period)" + (price.map { " at \($0)" } ?? "")
        case .payUpFront:
            "pay up front \(totalDuration)" + (price.map { " at \($0)" } ?? "")
        }
    }
}

public struct ProductLocalization: Sendable, Hashable, Codable {
    public var locale: String
    public var name: String?
    public var description: String?
    public var state: String?

    public init(locale: String, name: String? = nil, description: String? = nil, state: String? = nil) {
        self.locale = locale
        self.name = name
        self.description = description
        self.state = state
    }
}

public struct ProductPrice: Sendable, Hashable, Codable, CustomStringConvertible {
    public var amount: String
    public var currency: String?
    public var territory: String?

    public init(amount: String, currency: String? = nil, territory: String? = nil) {
        self.amount = amount
        self.currency = currency
        self.territory = territory
    }

    public var decimal: Decimal? {
        Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX"))
    }

    public var description: String {
        [amount, currency].compactMap { $0 }.joined(separator: " ")
    }
}

public struct CatalogProduct: Sendable, Hashable, Codable {
    public var productID: String
    public var referenceName: String?
    public var kind: ProductKind?
    public var groupName: String?
    public var groupID: String?
    public var groupLevel: Int?
    public var period: SubscriptionPeriod?
    public var introductoryOffer: IntroductoryOffer?
    public var price: ProductPrice?
    public var localizations: [ProductLocalization]
    public var state: String?
    public var familyShareable: Bool?
    public var sourceID: String?
    public var entitlements: [String]

    public init(
        productID: String,
        referenceName: String? = nil,
        kind: ProductKind? = nil,
        groupName: String? = nil,
        groupID: String? = nil,
        groupLevel: Int? = nil,
        period: SubscriptionPeriod? = nil,
        introductoryOffer: IntroductoryOffer? = nil,
        price: ProductPrice? = nil,
        localizations: [ProductLocalization] = [],
        state: String? = nil,
        familyShareable: Bool? = nil,
        sourceID: String? = nil,
        entitlements: [String] = []
    ) {
        self.productID = productID
        self.referenceName = referenceName
        self.kind = kind
        self.groupName = groupName
        self.groupID = groupID
        self.groupLevel = groupLevel
        self.period = period
        self.introductoryOffer = introductoryOffer
        self.price = price
        self.localizations = localizations
        self.state = state
        self.familyShareable = familyShareable
        self.sourceID = sourceID
        self.entitlements = entitlements
    }
}

public struct SubscriptionGroupInfo: Sendable, Hashable, Codable {
    public var id: String
    public var referenceName: String
    public var localizations: [GroupLocalization]

    public init(id: String, referenceName: String, localizations: [GroupLocalization] = []) {
        self.id = id
        self.referenceName = referenceName
        self.localizations = localizations
    }
}

public struct GroupLocalization: Sendable, Hashable, Codable {
    public var locale: String
    public var name: String?
    public var customAppName: String?
    public var state: String?

    public init(locale: String, name: String? = nil, customAppName: String? = nil, state: String? = nil) {
        self.locale = locale
        self.name = name
        self.customAppName = customAppName
        self.state = state
    }
}

public struct EntitlementInfo: Sendable, Hashable, Codable {
    public var id: String
    public var lookupKey: String
    public var displayName: String?
    public var productIDs: [String]

    public init(id: String, lookupKey: String, displayName: String? = nil, productIDs: [String]) {
        self.id = id
        self.lookupKey = lookupKey
        self.displayName = displayName
        self.productIDs = productIDs
    }
}

public struct PackageInfo: Sendable, Hashable, Codable {
    public var id: String
    public var lookupKey: String
    public var appStoreProductIDs: [String]
    public var otherStoreProductCount: Int

    public init(id: String, lookupKey: String, appStoreProductIDs: [String], otherStoreProductCount: Int = 0) {
        self.id = id
        self.lookupKey = lookupKey
        self.appStoreProductIDs = appStoreProductIDs
        self.otherStoreProductCount = otherStoreProductCount
    }
}

public struct OfferingInfo: Sendable, Hashable, Codable {
    public var id: String
    public var lookupKey: String
    public var isCurrent: Bool
    public var packages: [PackageInfo]

    public init(id: String, lookupKey: String, isCurrent: Bool, packages: [PackageInfo]) {
        self.id = id
        self.lookupKey = lookupKey
        self.isCurrent = isCurrent
        self.packages = packages
    }
}

public struct Catalog: Sendable, Hashable, Codable {
    public var source: AuditSource
    public var label: String
    public var storefront: String?
    public var products: [CatalogProduct]
    public var groups: [SubscriptionGroupInfo]
    public var entitlements: [EntitlementInfo]
    public var offerings: [OfferingInfo]
    public var archivedProductIDs: [String]
    public var notes: [String]

    public init(
        source: AuditSource,
        label: String,
        storefront: String? = nil,
        products: [CatalogProduct],
        groups: [SubscriptionGroupInfo] = [],
        entitlements: [EntitlementInfo] = [],
        offerings: [OfferingInfo] = [],
        archivedProductIDs: [String] = [],
        notes: [String] = []
    ) {
        self.source = source
        self.label = label
        self.storefront = storefront
        self.products = products
        self.groups = groups
        self.entitlements = entitlements
        self.offerings = offerings
        self.archivedProductIDs = archivedProductIDs
        self.notes = notes
    }

    public func product(_ productID: String) -> CatalogProduct? {
        products.first { $0.productID == productID }
    }
}

public enum LocaleCode {
    public static func normalized(_ code: String) -> String {
        code.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    public static func storeKit(_ code: String) -> String {
        code.replacingOccurrences(of: "-", with: "_")
    }
}

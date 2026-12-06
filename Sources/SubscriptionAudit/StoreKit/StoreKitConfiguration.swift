import Foundation

public struct StoreKitConfiguration: Sendable {
    public static let defaultStorefront = "USA"

    public let path: String
    public let text: String
    public let document: JSONDocument

    public init(path: String) throws {
        let expanded = NSString(string: path).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard url.pathExtension == "storekit" else {
            throw AuditError.storeKitFile(path: path, reason: "not a .storekit file")
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw AuditError.storeKitFile(path: path, reason: "cannot read the file")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw AuditError.storeKitFile(path: path, reason: "the file is not UTF-8 text")
        }
        try self.init(text: text, path: url.path)
    }

    public init(text: String, path: String) throws {
        self.path = path
        self.text = text
        do {
            self.document = try JSONDocument(text: text)
        } catch let error as JSONParseError {
            throw AuditError.storeKitFile(path: path, reason: "invalid JSON at \(error)")
        }
        guard let root = document.value.objectValue,
              root["products"] != nil || root["subscriptionGroups"] != nil || root["nonRenewingSubscriptions"] != nil else {
            throw AuditError.storeKitFile(path: path, reason: "not a StoreKit configuration file: it has no products, nonRenewingSubscriptions or subscriptionGroups")
        }
        let counts = IntroductoryOffer.periodCounts
        for group in root["subscriptionGroups"]?.arrayValue ?? [] {
            for subscription in group["subscriptions"]?.arrayValue ?? [] {
                if let count = subscription["introductoryOffer"]?["numberOfPeriods"]?.intValue, !counts.contains(count) {
                    let productID = subscription["productID"]?.stringValue ?? "a subscription"
                    throw AuditError.storeKitFile(path: path, reason: "\(productID): the introductory offer's numberOfPeriods is \(count); it must be \(counts.lowerBound) to \(counts.upperBound)")
                }
            }
        }
    }

    public var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    public var storefront: String? {
        document.value["settings"]?["_storefront"]?.stringValue
    }

    public var effectiveStorefront: String {
        storefront ?? Self.defaultStorefront
    }

    public var majorVersion: Int {
        document.value["version"]?["major"]?.intValue ?? 4
    }

    public func catalog() -> Catalog {
        let storefront = effectiveStorefront
        var products: [CatalogProduct] = []
        var groups: [SubscriptionGroupInfo] = []
        for item in document.value["products"]?.arrayValue ?? [] {
            products.append(Self.product(item, kind: Self.kind(item["type"]?.stringValue), storefront: storefront))
        }
        for item in document.value["nonRenewingSubscriptions"]?.arrayValue ?? [] {
            products.append(Self.product(item, kind: .nonRenewing, storefront: storefront))
        }
        for group in document.value["subscriptionGroups"]?.arrayValue ?? [] {
            let id = group["id"]?.stringValue ?? ""
            let name = group["name"]?.stringValue ?? id
            groups.append(SubscriptionGroupInfo(
                id: id,
                referenceName: name,
                localizations: (group["localizations"]?.arrayValue ?? []).map {
                    GroupLocalization(locale: $0["locale"]?.stringValue ?? "", name: $0["displayName"]?.stringValue, customAppName: $0["customAppName"]?.stringValue)
                }
            ))
            for item in group["subscriptions"]?.arrayValue ?? [] {
                var product = Self.product(item, kind: .autoRenewable, storefront: storefront)
                product.groupName = name
                product.groupID = id
                product.groupLevel = item["groupNumber"]?.intValue
                product.period = item["recurringSubscriptionPeriod"]?.stringValue.flatMap(SubscriptionPeriod.init(iso8601:))
                product.introductoryOffer = item["introductoryOffer"].flatMap(Self.offer)
                products.append(product)
            }
        }
        return Catalog(
            source: .storeKit,
            label: fileName,
            storefront: storefront,
            products: products.sorted { $0.productID < $1.productID },
            groups: groups
        )
    }

    static func kind(_ type: String?) -> ProductKind? {
        switch type {
        case "Consumable": .consumable
        case "NonConsumable": .nonConsumable
        case "NonRenewingSubscription": .nonRenewing
        case "RecurringSubscription": .autoRenewable
        default: nil
        }
    }

    static func typeName(_ kind: ProductKind) -> String {
        switch kind {
        case .consumable: "Consumable"
        case .nonConsumable: "NonConsumable"
        case .nonRenewing: "NonRenewingSubscription"
        case .autoRenewable: "RecurringSubscription"
        }
    }

    static func offer(_ value: JSONValue) -> IntroductoryOffer? {
        guard case .object = value,
              let period = value["subscriptionPeriod"]?.stringValue.flatMap(SubscriptionPeriod.init(iso8601:)) else {
            return nil
        }
        let mode: OfferMode
        switch value["paymentMode"]?.stringValue {
        case "free": mode = .freeTrial
        case "payAsYouGo": mode = .payAsYouGo
        case "payUpFront": mode = .payUpFront
        default: return nil
        }
        return IntroductoryOffer(
            mode: mode,
            period: period,
            numberOfPeriods: value["numberOfPeriods"]?.intValue ?? 1,
            price: mode == .freeTrial ? nil : value["displayPrice"]?.stringValue
        )
    }

    private static func product(_ item: JSONValue, kind: ProductKind?, storefront: String) -> CatalogProduct {
        CatalogProduct(
            productID: item["productID"]?.stringValue ?? "",
            referenceName: item["referenceName"]?.stringValue,
            kind: kind,
            price: item["displayPrice"]?.stringValue.map { ProductPrice(amount: $0, territory: storefront) },
            localizations: (item["localizations"]?.arrayValue ?? []).map {
                ProductLocalization(locale: $0["locale"]?.stringValue ?? "", name: $0["displayName"]?.stringValue, description: $0["description"]?.stringValue)
            },
            familyShareable: item["familyShareable"]?.boolValue,
            sourceID: item["internalID"]?.stringValue
        )
    }
}

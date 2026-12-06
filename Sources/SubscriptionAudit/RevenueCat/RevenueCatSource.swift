import Foundation

public struct RevenueCatSource: Sendable {
    static let base = "https://api.revenuecat.com"

    private let transport: any APITransport
    private let apiKey: String?

    public init(transport: any APITransport, apiKey: String?) {
        self.transport = transport
        self.apiKey = apiKey
    }

    public static func apiKey(from environment: [String: String]) throws -> String {
        guard let key = environment["REVENUECAT_API_KEY"], !key.isEmpty else {
            throw AuditError.missingEnvironment(["REVENUECAT_API_KEY"])
        }
        return key
    }

    public func load(projectID: String, appID: String? = nil) async throws -> Catalog {
        try Self.validate(projectID, name: "RevenueCat project id")
        if let appID {
            try Self.validate(appID, name: "RevenueCat app id")
        }
        let project = "/v2/projects/\(projectID)"

        let apps = try await list("\(project)/apps", query: [("limit", "100")])
        let appStoreApps = apps.filter { app in
            guard let id = app["id"]?.stringValue else { return false }
            switch app["type"]?.stringValue {
            case "app_store": return appID == nil || id == appID
            case "mac_app_store": return id == appID
            default: return false
            }
        }
        if let appID, appStoreApps.isEmpty {
            throw AuditError.invalidArgument("the RevenueCat project has no App Store or Mac App Store app with the id \(appID)")
        }
        let appStoreAppIDs = Set(appStoreApps.compactMap { $0["id"]?.stringValue })

        let allProducts = try await list("\(project)/products", query: [("limit", "100")])
        var productsByID: [String: JSONValue] = [:]
        for product in allProducts {
            if let id = product["id"]?.stringValue {
                productsByID[id] = product
            }
        }
        let activeProducts = allProducts.filter { $0["state"]?.stringValue != "inactive" }
        let appStoreProducts = activeProducts.filter { appStoreAppIDs.contains($0["app_id"]?.stringValue ?? "") }
        let otherCount = activeProducts.count - appStoreProducts.count
        let activeIdentifiers = Set(appStoreProducts.compactMap { $0["store_identifier"]?.stringValue })
        let archived = Set(allProducts
            .filter { $0["state"]?.stringValue == "inactive" && appStoreAppIDs.contains($0["app_id"]?.stringValue ?? "") }
            .compactMap { $0["store_identifier"]?.stringValue })
            .subtracting(activeIdentifiers)

        var entitlements: [EntitlementInfo] = []
        for entitlement in try await list("\(project)/entitlements", query: [("limit", "100")]) {
            guard entitlement["state"]?.stringValue != "inactive",
                  let id = entitlement["id"]?.stringValue else { continue }
            let products = try await list("\(project)/entitlements/\(QueryEncoding.encodePathSegment(id))/products", query: [("limit", "100")])
            entitlements.append(EntitlementInfo(
                id: id,
                lookupKey: entitlement["lookup_key"]?.stringValue ?? id,
                displayName: entitlement["display_name"]?.stringValue,
                productIDs: products
                    .filter { appStoreAppIDs.contains($0["app_id"]?.stringValue ?? "") }
                    .compactMap { $0["store_identifier"]?.stringValue }
                    .sorted()
            ))
        }

        var offerings: [OfferingInfo] = []
        for offering in try await list("\(project)/offerings", query: [("limit", "100")]) {
            guard offering["state"]?.stringValue != "inactive",
                  let id = offering["id"]?.stringValue else { continue }
            let packages = try await list(
                "\(project)/offerings/\(QueryEncoding.encodePathSegment(id))/packages",
                query: [("limit", "100"), ("expand", "items.product")]
            )
            offerings.append(OfferingInfo(
                id: id,
                lookupKey: offering["lookup_key"]?.stringValue ?? id,
                isCurrent: offering["is_current"]?.boolValue ?? false,
                packages: packages.map { package in
                    let products = (package["products"]?["items"]?.arrayValue ?? []).compactMap { association -> JSONValue? in
                        switch association["product"] {
                        case .object?: return association["product"]
                        case .string(let id)?: return productsByID[id]
                        default: return association["product_id"]?.stringValue.flatMap { productsByID[$0] }
                        }
                    }
                    let appStore = products.filter { appStoreAppIDs.contains($0["app_id"]?.stringValue ?? "") }
                    return PackageInfo(
                        id: package["id"]?.stringValue ?? "",
                        lookupKey: package["lookup_key"]?.stringValue ?? "",
                        appStoreProductIDs: appStore.compactMap { $0["store_identifier"]?.stringValue },
                        otherStoreProductCount: products.count - appStore.count
                    )
                }
            ))
        }

        let products = appStoreProducts.map { item -> CatalogProduct in
            let storeIdentifier = item["store_identifier"]?.stringValue ?? ""
            var product = CatalogProduct(
                productID: storeIdentifier,
                referenceName: item["display_name"]?.stringValue,
                kind: Self.kind(item),
                sourceID: item["id"]?.stringValue,
                entitlements: entitlements.filter { $0.productIDs.contains(storeIdentifier) }.map(\.lookupKey)
            )
            if case .object? = item["subscription"] {
                product.period = item["subscription"]?["duration"]?.stringValue.flatMap(SubscriptionPeriod.init(iso8601:))
                if let trial = item["subscription"]?["trial_duration"]?.stringValue.flatMap(SubscriptionPeriod.init(iso8601:)) {
                    product.introductoryOffer = IntroductoryOffer(mode: .freeTrial, period: trial)
                }
            }
            return product
        }

        var notes: [String] = []
        if appStoreAppIDs.isEmpty {
            notes.append("the project has no App Store app, so no RevenueCat product was compared; give the RevenueCat app id to compare a Mac App Store app")
        }
        if otherCount > 0 {
            notes.append("\(otherCount) product\(otherCount == 1 ? "" : "s") of other stores or apps left out")
        }
        return Catalog(
            source: .revenueCat,
            label: "project \(projectID)",
            products: products.sorted { $0.productID < $1.productID },
            entitlements: entitlements,
            offerings: offerings,
            archivedProductIDs: archived.sorted(),
            notes: notes
        )
    }

    static func kind(_ product: JSONValue) -> ProductKind? {
        switch product["type"]?.stringValue {
        case "subscription": .autoRenewable
        case "non_renewing_subscription": .nonRenewing
        case "consumable": .consumable
        case "non_consumable": .nonConsumable
        case "one_time":
            switch product["one_time"]?["is_consumable"]?.boolValue {
            case true?: .consumable
            case false?: .nonConsumable
            default: nil
            }
        default: nil
        }
    }

    private static func validate(_ id: String, name: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        guard !id.isEmpty, id.unicodeScalars.allSatisfy(allowed.contains) else {
            throw AuditError.invalidArgument("the \(name) may only contain letters, digits, '_' and '-'")
        }
    }

    private func list(_ path: String, query: [(String, String)]) async throws -> [JSONValue] {
        var items: [JSONValue] = []
        var next: String? = path + "?" + query.map { "\(QueryEncoding.encode($0.0))=\(QueryEncoding.encode($0.1))" }.joined(separator: "&")
        var pages = 0
        while let current = next {
            pages += 1
            if pages > 50 {
                throw AuditError.invalidResponse(source: .revenueCat, path: path, reason: "more than 50 pages")
            }
            let document = try await fetch(current, path: path)
            guard let pageItems = document["items"]?.arrayValue else {
                throw AuditError.invalidResponse(source: .revenueCat, path: path, reason: "the list has no items")
            }
            items += pageItems
            next = document["next_page"]?.stringValue
        }
        return items
    }

    private func fetch(_ pathAndQuery: String, path: String) async throws -> JSONValue {
        let text = pathAndQuery.hasPrefix("http") ? pathAndQuery : Self.base + pathAndQuery
        guard let url = URL(string: text), url.scheme == "https", url.host == "api.revenuecat.com" else {
            throw AuditError.invalidResponse(source: .revenueCat, path: path, reason: "the next page is not on https://api.revenuecat.com")
        }
        var headers = ["Accept": "application/json"]
        if let apiKey {
            headers["Authorization"] = "Bearer \(apiKey)"
        }
        let response: APIResponse
        do {
            response = try await transport.get(APIRequest(url: url, headers: headers))
        } catch let error as AuditError {
            throw error
        } catch {
            throw AuditError.network(source: .revenueCat, path: path, reason: error.localizedDescription)
        }
        guard (200..<300).contains(response.status) else {
            let detail = (try? JSONDocument(data: response.body).value)?["message"]?.stringValue
            throw AuditError.http(source: .revenueCat, status: response.status, path: path, detail: detail)
        }
        do {
            return try JSONDocument(data: response.body).value
        } catch {
            throw AuditError.invalidResponse(source: .revenueCat, path: path, reason: "the body is not JSON")
        }
    }
}

import CryptoKit
import Foundation

public struct StoreKitFixPlan: Sendable, Hashable, Codable {
    public var path: String
    public var changes: [String]
    public var skipped: [String]
    public var diff: String
    public var token: String?
    public var originalSHA256: String
    public var updatedText: String

    public var hasChanges: Bool {
        !changes.isEmpty
    }

    public var summary: String {
        summary(showing: path)
    }

    public func summary(showing displayPath: String) -> String {
        var lines: [String] = []
        if changes.isEmpty {
            lines.append("\(URL(fileURLWithPath: path).lastPathComponent) already matches App Store Connect. Nothing to write.")
        } else {
            lines.append("\(changes.count) change\(changes.count == 1 ? "" : "s") to \(displayPath):")
            lines += changes.map { "- \($0)" }
        }
        if !skipped.isEmpty {
            lines.append("Not changed:")
            lines += skipped.map { "- \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}

public enum StoreKitFixer {
    public static func plan(configuration: StoreKitConfiguration, appStoreConnect: Catalog) -> StoreKitFixPlan {
        var builder = Builder(configuration: configuration, asc: appStoreConnect)
        builder.run()
        var document = configuration.document
        document.value = .object(builder.root)
        let updated = builder.changes.isEmpty ? configuration.text : document.serialized()
        let name = URL(fileURLWithPath: configuration.path).lastPathComponent
        let originalHash = sha256(configuration.text)
        let diff = UnifiedDiff.make(old: configuration.text, new: updated, oldLabel: "a/\(name)", newLabel: "b/\(name)")
        return StoreKitFixPlan(
            path: configuration.path,
            changes: builder.changes,
            skipped: builder.skipped,
            diff: diff,
            token: builder.changes.isEmpty ? nil : token(fileName: name, originalHash: originalHash, updatedHash: sha256(updated)),
            originalSHA256: originalHash,
            updatedText: updated
        )
    }

    public static func apply(_ plan: StoreKitFixPlan) throws {
        guard plan.hasChanges else {
            throw AuditError.fix("the plan has no changes")
        }
        let target = URL(fileURLWithPath: plan.path).resolvingSymlinksInPath()
        guard target.pathExtension == "storekit" else {
            throw AuditError.fix("only .storekit files are written")
        }
        guard let data = FileManager.default.contents(atPath: target.path), let current = String(data: data, encoding: .utf8) else {
            throw AuditError.fix("cannot read \(plan.path)")
        }
        guard sha256(current) == plan.originalSHA256 else {
            throw AuditError.fix("\(plan.path) changed after the preview. Run the preview again and review the new diff.")
        }
        guard FileManager.default.isWritableFile(atPath: target.path) else {
            throw AuditError.fix("\(plan.path) is read-only, so it was not changed. Make it writable if the change should be written.")
        }
        do {
            try Data(plan.updatedText.utf8).write(to: target, options: .atomic)
        } catch {
            throw AuditError.fix("cannot write \(plan.path): \(error.localizedDescription)")
        }
    }

    public static func token(fileName: String, originalHash: String, updatedHash: String) -> String {
        String(sha256("subscription-audit fix\n\(fileName)\n\(originalHash)\n\(updatedHash)").prefix(20))
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func shortID(_ seed: String) -> String {
        String(sha256(seed).prefix(8)).uppercased()
    }

    struct Builder {
        let configuration: StoreKitConfiguration
        let asc: Catalog
        let writePrices: Bool
        let storefront: String
        let versionFour: Bool
        var root: JSONObject
        var changes: [String] = []
        var skipped: [String] = []

        init(configuration: StoreKitConfiguration, asc: Catalog) {
            self.configuration = configuration
            self.asc = asc
            self.storefront = configuration.effectiveStorefront
            self.writePrices = asc.storefront == nil || asc.storefront == configuration.effectiveStorefront
            self.versionFour = configuration.majorVersion >= 4
            self.root = configuration.document.value.objectValue ?? JSONObject()
        }

        mutating func run() {
            if !writePrices {
                skipped.append("prices and introductory offers: App Store Connect values are for \(asc.storefront ?? "another territory") and the file's storefront is \(storefront)")
            }
            for product in asc.products {
                if let state = product.state, Auditor.removedStates.contains(state) {
                    skipped.append("\(product.productID): removed from sale in App Store Connect")
                    continue
                }
                guard let kind = product.kind else {
                    skipped.append("\(product.productID): unknown product type")
                    continue
                }
                let location = locate(product.productID)
                switch (kind, location) {
                case (.autoRenewable, .subscription(let group, let index)):
                    updateSubscription(product, group: group, index: index)
                case (.consumable, .product(let index)), (.nonConsumable, .product(let index)):
                    updateItem(product, list: "products", index: index)
                case (.nonRenewing, .nonRenewing(let index)):
                    updateItem(product, list: "nonRenewingSubscriptions", index: index)
                case (_, .none):
                    add(product, kind: kind)
                default:
                    skipped.append("\(product.productID): \(kind.displayName) in App Store Connect, but in another section of the file; move it in Xcode")
                }
            }
            for group in asc.groups {
                syncGroupLocalizations(group)
            }
            for product in configuration.catalog().products where asc.product(product.productID) == nil {
                skipped.append("\(product.productID): not in App Store Connect, left as it is")
            }
        }

        enum Location {
            case product(Int)
            case nonRenewing(Int)
            case subscription(group: Int, index: Int)
            case none
        }

        func locate(_ productID: String) -> Location {
            if let index = (root["products"]?.arrayValue ?? []).firstIndex(where: { $0["productID"]?.stringValue == productID }) {
                return .product(index)
            }
            if let index = (root["nonRenewingSubscriptions"]?.arrayValue ?? []).firstIndex(where: { $0["productID"]?.stringValue == productID }) {
                return .nonRenewing(index)
            }
            for (groupIndex, group) in (root["subscriptionGroups"]?.arrayValue ?? []).enumerated() {
                if let index = (group["subscriptions"]?.arrayValue ?? []).firstIndex(where: { $0["productID"]?.stringValue == productID }) {
                    return .subscription(group: groupIndex, index: index)
                }
            }
            return .none
        }

        mutating func updateItem(_ product: CatalogProduct, list: String, index: Int) {
            var items = root[list]?.arrayValue ?? []
            guard var object = items[index].objectValue else { return }
            updateCommon(&object, product)
            if list == "products", let kind = product.kind {
                setString(&object, "type", StoreKitConfiguration.typeName(kind), product.productID)
            }
            items[index] = .object(object)
            root[list] = .array(items)
        }

        mutating func updateSubscription(_ product: CatalogProduct, group: Int, index: Int) {
            var groups = root["subscriptionGroups"]?.arrayValue ?? []
            guard var groupObject = groups[group].objectValue else { return }
            var subscriptions = groupObject["subscriptions"]?.arrayValue ?? []
            guard var object = subscriptions[index].objectValue else { return }
            updateCommon(&object, product)
            if let period = product.period,
               object["recurringSubscriptionPeriod"]?.stringValue.flatMap(SubscriptionPeriod.init(iso8601:)) != period {
                setString(&object, "recurringSubscriptionPeriod", period.iso8601, product.productID)
            }
            if let level = product.groupLevel, object["groupNumber"]?.intValue != level {
                changes.append("\(product.productID): groupNumber \(object["groupNumber"]?.intValue.map(String.init) ?? "none") -> \(level)")
                object["groupNumber"] = .integer(level)
            }
            if writePrices {
                updateOffer(&object, product)
            }
            subscriptions[index] = .object(object)
            groupObject["subscriptions"] = .array(subscriptions)
            groups[group] = .object(groupObject)
            root["subscriptionGroups"] = .array(groups)
        }

        mutating func updateCommon(_ object: inout JSONObject, _ product: CatalogProduct) {
            if let name = product.referenceName {
                setString(&object, "referenceName", name, product.productID)
            }
            if let shareable = product.familyShareable, object["familyShareable"]?.boolValue != shareable {
                changes.append("\(product.productID): familyShareable \(object["familyShareable"]?.boolValue.map(String.init) ?? "none") -> \(shareable)")
                object["familyShareable"] = .bool(shareable)
            }
            if writePrices, let price = product.price.flatMap(Self.amount) {
                let current = object["displayPrice"]?.stringValue
                if current.flatMap({ Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }) != Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) {
                    changes.append("\(product.productID): displayPrice \(current ?? "none") -> \(price)")
                    object["displayPrice"] = .string(price)
                }
            }
            var localizations = object["localizations"]?.arrayValue ?? []
            for localization in product.localizations.sorted(by: { $0.locale < $1.locale }) {
                let target = LocaleCode.normalized(localization.locale)
                if let index = localizations.firstIndex(where: { LocaleCode.normalized($0["locale"]?.stringValue ?? "") == target }),
                   var entry = localizations[index].objectValue {
                    var changed: [String] = []
                    if let name = localization.name, entry["displayName"]?.stringValue != name {
                        entry["displayName"] = .string(name)
                        changed.append("displayName")
                    }
                    if let description = localization.description, entry["description"]?.stringValue != description {
                        entry["description"] = .string(description)
                        changed.append("description")
                    }
                    if !changed.isEmpty {
                        changes.append("\(product.productID): \(localization.locale) \(changed.joined(separator: " and ")) updated")
                        localizations[index] = .object(entry)
                    }
                } else {
                    localizations.append(Self.localizationObject(localization))
                    changes.append("\(product.productID): \(localization.locale) localization added")
                }
            }
            if object["localizations"] != nil || !localizations.isEmpty {
                object["localizations"] = .array(localizations)
            }
        }

        mutating func updateOffer(_ object: inout JSONObject, _ product: CatalogProduct) {
            let current = object["introductoryOffer"].flatMap(StoreKitConfiguration.offer)
            let wanted = product.introductoryOffer
            switch (current, wanted) {
            case (nil, nil):
                return
            case (_?, nil):
                changes.append("\(product.productID): introductoryOffer \(current!.description) -> none")
                object["introductoryOffer"] = .null
            case (nil, let offer?):
                changes.append("\(product.productID): introductoryOffer none -> \(offer.description)")
                object["introductoryOffer"] = .object(offerObject(offer, productID: product.productID, existing: nil))
            case (let existing?, let offer?):
                let priceDiffers = offer.mode != .freeTrial && offer.price != nil
                    && existing.price.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } != offer.price.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
                if existing.mode != offer.mode || existing.period != offer.period || existing.numberOfPeriods != offer.numberOfPeriods || priceDiffers {
                    changes.append("\(product.productID): introductoryOffer \(existing.description) -> \(offer.description)")
                    object["introductoryOffer"] = .object(offerObject(offer, productID: product.productID, existing: object["introductoryOffer"]?.objectValue))
                }
            }
        }

        func offerObject(_ offer: IntroductoryOffer, productID: String, existing: JSONObject?) -> JSONObject {
            var object = existing ?? JSONObject(sorted: ["internalID": .string(StoreKitFixer.shortID("\(productID) introductory offer"))])
            object["paymentMode"] = .string(Self.paymentMode(offer.mode))
            object["subscriptionPeriod"] = .string(offer.period.iso8601)
            if offer.mode == .payAsYouGo || offer.numberOfPeriods != 1 || object["numberOfPeriods"] != nil {
                object["numberOfPeriods"] = .integer(offer.numberOfPeriods)
            }
            if offer.mode == .freeTrial {
                object["displayPrice"] = nil
            } else if let price = offer.price.flatMap({ Self.amount(ProductPrice(amount: $0)) }) {
                object["displayPrice"] = .string(price)
            } else if object["displayPrice"] == nil {
                object["displayPrice"] = .string("0")
            }
            return object
        }

        mutating func add(_ product: CatalogProduct, kind: ProductKind) {
            let price = writePrices ? product.price.flatMap(Self.amount) : nil
            var values: [String: JSONValue] = [
                "displayPrice": .string(price ?? "0"),
                "familyShareable": .bool(product.familyShareable ?? false),
                "internalID": .string(product.sourceID ?? StoreKitFixer.shortID(product.productID)),
                "localizations": .array(product.localizations.sorted { $0.locale < $1.locale }.map(Self.localizationObject)),
                "productID": .string(product.productID),
                "referenceName": .string(product.referenceName ?? product.productID),
                "type": .string(StoreKitConfiguration.typeName(kind))
            ]
            let priceNote = price == nil ? "; no App Store Connect price for \(storefront), set displayPrice in Xcode" : ""
            switch kind {
            case .consumable, .nonConsumable, .nonRenewing:
                let list = kind == .nonRenewing ? "nonRenewingSubscriptions" : "products"
                var items = root[list]?.arrayValue ?? []
                items.append(.object(JSONObject(sorted: values)))
                root[list] = .array(items)
                changes.append("\(product.productID): added as \(kind.displayName)\(priceNote)")
            case .autoRenewable:
                var groups = root["subscriptionGroups"]?.arrayValue ?? []
                let groupName = product.groupName ?? "Subscriptions"
                var groupIndex = groups.firstIndex { $0["name"]?.stringValue == groupName }
                if groupIndex == nil {
                    groups.append(.object(JSONObject(sorted: [
                        "id": .string(product.groupID ?? StoreKitFixer.shortID(groupName)),
                        "localizations": .array([]),
                        "name": .string(groupName),
                        "subscriptions": .array([])
                    ])))
                    groupIndex = groups.count - 1
                    changes.append("group \(groupName): added")
                }
                guard var group = groups[groupIndex!].objectValue else { return }
                values["adHocOffers"] = .array([])
                values["codeOffers"] = .array([])
                values["groupNumber"] = .integer(product.groupLevel ?? 1)
                values["introductoryOffer"] = writePrices ? product.introductoryOffer.map { .object(offerObject($0, productID: product.productID, existing: nil)) } ?? .null : .null
                values["recurringSubscriptionPeriod"] = .string((product.period ?? SubscriptionPeriod(value: 1, unit: .month)).iso8601)
                values["subscriptionGroupID"] = group["id"] ?? .null
                if versionFour {
                    values["winbackOffers"] = .array([])
                }
                var subscriptions = group["subscriptions"]?.arrayValue ?? []
                subscriptions.append(.object(JSONObject(sorted: values)))
                group["subscriptions"] = .array(subscriptions)
                groups[groupIndex!] = .object(group)
                root["subscriptionGroups"] = .array(groups)
                changes.append("\(product.productID): added to group \(groupName)\(priceNote)")
            }
        }

        mutating func syncGroupLocalizations(_ group: SubscriptionGroupInfo) {
            var groups = root["subscriptionGroups"]?.arrayValue ?? []
            guard let index = groups.firstIndex(where: { $0["name"]?.stringValue == group.referenceName }),
                  var object = groups[index].objectValue else { return }
            var localizations = object["localizations"]?.arrayValue ?? []
            var changed = false
            for localization in group.localizations.sorted(by: { $0.locale < $1.locale }) {
                guard let name = localization.name else { continue }
                let target = LocaleCode.normalized(localization.locale)
                var entry = localizations.first { LocaleCode.normalized($0["locale"]?.stringValue ?? "") == target }?.objectValue
                    ?? JSONObject(sorted: ["locale": .string(LocaleCode.storeKit(localization.locale))])
                let before = entry
                entry["displayName"] = .string(name)
                if let appName = localization.customAppName, !appName.isEmpty {
                    entry["customAppName"] = .string(appName)
                }
                guard entry != before else { continue }
                if let position = localizations.firstIndex(where: { LocaleCode.normalized($0["locale"]?.stringValue ?? "") == target }) {
                    localizations[position] = .object(entry)
                    changes.append("group \(group.referenceName): \(localization.locale) localization updated")
                } else {
                    localizations.append(.object(entry))
                    changes.append("group \(group.referenceName): \(localization.locale) localization added")
                }
                changed = true
            }
            if changed {
                object["localizations"] = .array(localizations)
                groups[index] = .object(object)
                root["subscriptionGroups"] = .array(groups)
            }
        }

        mutating func setString(_ object: inout JSONObject, _ key: String, _ value: String, _ productID: String) {
            let current = object[key]?.stringValue
            guard current != value else { return }
            changes.append("\(productID): \(key) \(current.map { "\"\($0)\"" } ?? "none") -> \"\(value)\"")
            object[key] = .string(value)
        }

        static func localizationObject(_ localization: ProductLocalization) -> JSONValue {
            .object(JSONObject(sorted: [
                "description": .string(localization.description ?? ""),
                "displayName": .string(localization.name ?? ""),
                "locale": .string(LocaleCode.storeKit(localization.locale))
            ]))
        }

        static func paymentMode(_ mode: OfferMode) -> String {
            switch mode {
            case .freeTrial: "free"
            case .payAsYouGo: "payAsYouGo"
            case .payUpFront: "payUpFront"
            }
        }

        static func amount(_ price: ProductPrice) -> String? {
            price.decimal.map { "\($0)" }
        }
    }
}

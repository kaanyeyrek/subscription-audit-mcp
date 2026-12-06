import Foundation

public struct SourceSummary: Sendable, Hashable, Codable {
    public var source: AuditSource
    public var label: String
    public var products: Int
    public var detail: String
    public var notes: [String]
}

public struct AuditReport: Sendable, Hashable, Codable {
    public var sources: [SourceSummary]
    public var territory: String
    public var locales: [String]
    public var findings: [Finding]
    public var errors: Int
    public var warnings: Int
    public var infos: Int
    public var hiddenBelowSeverity: Int

    public var hasErrors: Bool {
        errors > 0
    }
}

public enum Auditor {
    static let blockingStates: [String: Severity] = [
        "DEVELOPER_ACTION_NEEDED": .error,
        "REJECTED": .error,
        "MISSING_METADATA": .warning,
        "WAITING_FOR_UPLOAD": .warning,
        "DEVELOPER_REMOVED_FROM_SALE": .warning,
        "REMOVED_FROM_SALE": .warning,
        "READY_TO_SUBMIT": .info
    ]

    static let removedStates: Set<String> = ["DEVELOPER_REMOVED_FROM_SALE", "REMOVED_FROM_SALE"]

    static let fixTool = "preview_storekit_fix (subscription-audit fix-storekit on the command line)"

    static func name(_ catalog: Catalog) -> String {
        catalog.source == .storeKit ? catalog.label : catalog.source.displayName
    }

    public static func audit(
        _ catalogs: [Catalog],
        territory: String,
        locales: [String] = [],
        minimumSeverity: Severity = .info
    ) -> AuditReport {
        let asc = catalogs.first { $0.source == .appStoreConnect }
        let storeKit = catalogs.first { $0.source == .storeKit }
        let revenueCat = catalogs.first { $0.source == .revenueCat }
        let ordered = catalogs.sorted { $0.source < $1.source }
        var findings: [Finding] = []

        let storefront = storeKit.map { $0.storefront ?? StoreKitConfiguration.defaultStorefront }
        let sameStorefront = storefront == nil || storefront == territory
        if let storeKit, let storefront, asc != nil, !sameStorefront {
            findings.append(Finding(
                code: .storefrontMismatch,
                severity: .info,
                subject: storeKit.label,
                message: "Prices and introductory offers were not compared: the file's storefront is \(storefront) and the audit territory is \(territory).",
                values: [SourceValue(.appStoreConnect, "prices and offers in \(territory)"), SourceValue(.storeKit, "storefront \(storefront)")],
                suggestion: "Run the audit with territory \(storefront) to compare prices and introductory offers."
            ))
        }

        let productIDs = Set(ordered.flatMap { $0.products.map(\.productID) }).sorted()
        for productID in productIDs {
            findings += presence(productID, catalogs: ordered, asc: asc, storeKit: storeKit, revenueCat: revenueCat)
            findings += comparison(productID, catalogs: ordered, asc: asc, storeKit: storeKit, revenueCat: revenueCat, sameStorefront: sameStorefront)
        }
        if let asc {
            findings += states(asc)
        }
        if !locales.isEmpty {
            if let asc {
                findings += missingLocalizations(asc, locales: locales, severity: .warning)
            } else if let storeKit {
                findings += missingLocalizations(storeKit, locales: locales, severity: .info)
            }
        }
        for catalog in ordered where catalog.source != .revenueCat {
            findings += duplicates(catalog)
        }
        if let revenueCat {
            findings += entitlementFindings(revenueCat)
            findings += packageFindings(revenueCat, asc: asc, storeKit: storeKit)
        }

        let codeOrder = Dictionary(uniqueKeysWithValues: FindingCode.allCases.enumerated().map { ($1, $0) })
        findings.sort {
            if $0.severity != $1.severity { return $0.severity > $1.severity }
            if $0.code != $1.code { return codeOrder[$0.code]! < codeOrder[$1.code]! }
            return $0.subject < $1.subject
        }
        let shown = findings.filter { $0.severity >= minimumSeverity }
        return AuditReport(
            sources: ordered.map { summary($0, territory: territory) },
            territory: territory,
            locales: locales,
            findings: shown,
            errors: shown.filter { $0.severity == .error }.count,
            warnings: shown.filter { $0.severity == .warning }.count,
            infos: shown.filter { $0.severity == .info }.count,
            hiddenBelowSeverity: findings.count - shown.count
        )
    }

    private static func summary(_ catalog: Catalog, territory: String) -> SourceSummary {
        let count = catalog.products.count
        var parts = ["\(count) product\(count == 1 ? "" : "s")"]
        switch catalog.source {
        case .appStoreConnect:
            parts.append("\(catalog.groups.count) subscription group\(catalog.groups.count == 1 ? "" : "s")")
            parts.append("prices in \(territory)")
        case .storeKit:
            parts.append("storefront \(catalog.storefront ?? StoreKitConfiguration.defaultStorefront)")
        case .revenueCat:
            parts.append("\(catalog.entitlements.count) entitlement\(catalog.entitlements.count == 1 ? "" : "s")")
            parts.append("\(catalog.offerings.count) offering\(catalog.offerings.count == 1 ? "" : "s")")
        }
        return SourceSummary(source: catalog.source, label: catalog.label, products: count, detail: parts.joined(separator: ", "), notes: catalog.notes)
    }

    private static func presence(
        _ productID: String,
        catalogs: [Catalog],
        asc: Catalog?,
        storeKit: Catalog?,
        revenueCat: Catalog?
    ) -> [Finding] {
        let values = catalogs.map { catalog in
            SourceValue(catalog.source, catalog.product(productID) != nil ? "present" : (catalog.archivedProductIDs.contains(productID) ? "archived" : "missing"))
        }
        if let asc, asc.product(productID) == nil {
            let holders = catalogs.filter { $0.product(productID) != nil }.map(name)
            return [Finding(
                code: .missingInAppStoreConnect,
                severity: .error,
                subject: productID,
                message: "In \(list(holders)) but not in App Store Connect (\(asc.label)).",
                values: values,
                suggestion: "Create it in App Store Connect with exactly this product ID, or remove it from \(list(holders)) if it is a leftover."
            )]
        }
        var findings: [Finding] = []
        let removed = asc?.product(productID)?.state.map(removedStates.contains) ?? false
        if let storeKit, storeKit.product(productID) == nil {
            findings.append(Finding(
                code: .missingInStoreKit,
                severity: removed ? .info : .warning,
                subject: productID,
                message: "Not in \(storeKit.label), so StoreKit Testing cannot sell it" + (removed ? "; it is removed from sale in App Store Connect." : "."),
                values: values,
                suggestion: asc == nil
                    ? "Add it to \(storeKit.label) in Xcode's StoreKit editor."
                    : "Run \(fixTool) to add it with the values from App Store Connect."
            ))
        }
        let holders = catalogs.filter { $0.product(productID) != nil }.map(name)
        if let revenueCat, revenueCat.product(productID) == nil, revenueCat.archivedProductIDs.contains(productID) {
            findings.append(Finding(
                code: .missingInRevenueCat,
                severity: removed ? .info : .warning,
                subject: productID,
                message: removed
                    ? "Archived in RevenueCat (\(revenueCat.label)) and removed from sale in App Store Connect."
                    : "Archived in RevenueCat (\(revenueCat.label)), but \(list(holders)) still \(holders.count == 1 ? "has" : "have") it.",
                values: values,
                suggestion: removed
                    ? "Nothing to change if the product is retired."
                    : "Unarchive it in RevenueCat if it is still sold; if it is retired, remove it from sale in App Store Connect."
            ))
        } else if let revenueCat, revenueCat.product(productID) == nil, !(revenueCat.entitlements.isEmpty && revenueCat.offerings.isEmpty && revenueCat.products.isEmpty) {
            findings.append(Finding(
                code: .missingInRevenueCat,
                severity: removed ? .info : .warning,
                subject: productID,
                message: "Not imported in RevenueCat (\(revenueCat.label)) for the App Store app" + (removed ? "; it is removed from sale in App Store Connect." : "."),
                values: values,
                suggestion: "Import it in RevenueCat under Product catalog > Products, then attach it to an entitlement."
            ))
        }
        return findings
    }

    private static func comparison(
        _ productID: String,
        catalogs: [Catalog],
        asc: Catalog?,
        storeKit: Catalog?,
        revenueCat: Catalog?,
        sameStorefront: Bool
    ) -> [Finding] {
        var findings: [Finding] = []
        let present = catalogs.compactMap { catalog in catalog.product(productID).map { (catalog, $0) } }
        guard present.count >= 2 else {
            return []
        }

        let kinds = present.compactMap { pair in pair.1.kind.map { (pair.0, $0) } }
        if Set(kinds.map(\.1)).count > 1 {
            let reference = asc?.product(productID)?.kind
            let others = kinds.filter { $0.1 != reference }.map { name($0.0) }
            findings.append(Finding(
                code: .typeMismatch,
                severity: .error,
                subject: productID,
                message: "The product type differs.",
                values: kinds.map { SourceValue($0.0.source, $0.1.displayName) },
                suggestion: reference.map { "App Store Connect decides the type: make it a \($0.displayName) in \(list(others))." }
                    ?? "Use the same product type in every source."
            ))
            return findings
        }

        let periods = present.compactMap { pair in pair.1.period.map { (pair.0, $0) } }
        if Set(periods.map(\.1)).count > 1 {
            let reference = asc?.product(productID)?.period
            findings.append(Finding(
                code: .durationMismatch,
                severity: .error,
                subject: productID,
                message: "The subscription period differs.",
                values: periods.map { SourceValue($0.0.source, $0.1.iso8601) },
                suggestion: reference.map { "App Store Connect has \($0.iso8601). Set the same period in \(list(periods.filter { $0.1 != reference }.map { name($0.0) }))." }
                    ?? "Use the same subscription period in every source."
            ))
        }

        let ascProduct = asc?.product(productID)
        let storeKitProduct = storeKit?.product(productID)
        let isSubscription = (ascProduct?.kind ?? storeKitProduct?.kind) == .autoRenewable
        var trialReported = false
        if isSubscription, sameStorefront, let ascProduct, let storeKitProduct {
            let ascOffer = ascProduct.introductoryOffer
            let fileOffer = storeKitProduct.introductoryOffer
            let offerValues = [
                SourceValue(.appStoreConnect, ascOffer?.description ?? "none"),
                SourceValue(.storeKit, fileOffer?.description ?? "none")
            ]
            let fix = "App Store Connect is the reference; \(fixTool) writes its offer into \(storeKit!.label)."
            switch (ascOffer, fileOffer) {
            case (nil, nil):
                break
            case let (a?, f?) where a.mode == f.mode && a.mode == .freeTrial:
                if a.totalDuration != f.totalDuration {
                    var values = offerValues.map { SourceValue($0.source, $0.value.replacingOccurrences(of: "free trial ", with: "")) }
                    if let rcTrial = revenueCat?.product(productID)?.introductoryOffer {
                        values.append(SourceValue(.revenueCat, rcTrial.totalDuration.iso8601))
                    }
                    findings.append(Finding(
                        code: .trialLengthMismatch,
                        severity: .warning,
                        subject: productID,
                        message: "The free trial length differs.",
                        values: values,
                        suggestion: fix
                    ))
                    trialReported = true
                }
            case let (a?, f?) where a.mode == f.mode:
                let priceDiffers = a.price != nil && a.price.flatMap { ProductPrice(amount: $0).decimal } != f.price.flatMap { ProductPrice(amount: $0).decimal }
                if a.period != f.period || a.numberOfPeriods != f.numberOfPeriods || priceDiffers {
                    findings.append(Finding(code: .introOfferMismatch, severity: .warning, subject: productID, message: "The introductory offer differs.", values: offerValues, suggestion: fix))
                }
            default:
                findings.append(Finding(code: .introOfferMismatch, severity: .warning, subject: productID, message: "The introductory offer differs.", values: offerValues, suggestion: fix))
            }
        }

        if !trialReported, isSubscription, let rcTrial = revenueCat?.product(productID)?.introductoryOffer {
            let referenceSource: AuditSource? = ascProduct != nil ? .appStoreConnect : (storeKitProduct != nil ? .storeKit : nil)
            let referenceOffer = ascProduct?.introductoryOffer ?? (ascProduct == nil ? storeKitProduct?.introductoryOffer : nil)
            if let referenceSource {
                let referenceTrial = referenceOffer?.mode == .freeTrial ? referenceOffer?.totalDuration : nil
                if referenceTrial != rcTrial.totalDuration {
                    findings.append(Finding(
                        code: .trialLengthMismatch,
                        severity: .warning,
                        subject: productID,
                        message: "RevenueCat has a different free trial length.",
                        values: [
                            SourceValue(referenceSource, referenceTrial?.iso8601 ?? (referenceOffer.map { "no free trial (\($0.description))" } ?? "no free trial")),
                            SourceValue(.revenueCat, rcTrial.totalDuration.iso8601)
                        ],
                        suggestion: "Re-import the product in RevenueCat so it reads the trial from App Store Connect again."
                    ))
                }
            }
        }

        if sameStorefront, let ascPrice = ascProduct?.price, let filePrice = storeKitProduct?.price,
           let a = ascPrice.decimal, let f = filePrice.decimal, a != f {
            findings.append(Finding(
                code: .priceMismatch,
                severity: .warning,
                subject: productID,
                message: "The price in \(ascPrice.territory ?? "the territory") differs.",
                values: [SourceValue(.appStoreConnect, ascPrice.description), SourceValue(.storeKit, filePrice.amount)],
                suggestion: "Set displayPrice to \(ascPrice.amount) in \(storeKit!.label); \(fixTool) can do it."
            ))
        }
        return findings
    }

    private static func states(_ asc: Catalog) -> [Finding] {
        var findings: [Finding] = []
        for product in asc.products {
            guard let state = product.state, let severity = blockingStates[state] else { continue }
            let message: String
            switch state {
            case "READY_TO_SUBMIT":
                message = "Ready to Submit: complete, but it cannot be bought until it is submitted and approved."
            case "MISSING_METADATA":
                message = "Missing Metadata: a required field is empty, so it cannot be submitted or sold."
            case "WAITING_FOR_UPLOAD":
                message = "Waiting for Upload: the hosted content has not been uploaded."
            case "DEVELOPER_ACTION_NEEDED":
                message = "Developer Action Needed: App Review sent it back with a request."
            case "REJECTED":
                message = "Rejected by App Review."
            default:
                message = "Removed from sale."
            }
            findings.append(Finding(
                code: .blockedState,
                severity: severity,
                subject: product.productID,
                message: message,
                values: [SourceValue(.appStoreConnect, state)],
                suggestion: state == "READY_TO_SUBMIT"
                    ? "Submit it with the next app version."
                    : "Open it in App Store Connect; the message at the top of the page names what is missing or why it was returned."
            ))
        }
        for group in asc.groups {
            for localization in group.localizations where localization.state == "REJECTED" {
                findings.append(Finding(
                    code: .blockedState,
                    severity: .error,
                    subject: "group \(group.referenceName) \(localization.locale)",
                    message: "The subscription group localization was rejected by App Review.",
                    values: [SourceValue(.appStoreConnect, "REJECTED")],
                    suggestion: "Fix the group display name for \(localization.locale) in App Store Connect and submit it again."
                ))
            }
        }
        return findings
    }

    private static func missingLocalizations(_ catalog: Catalog, locales: [String], severity: Severity) -> [Finding] {
        var findings: [Finding] = []
        func missing(_ existing: [String]) -> [String] {
            let normalized = Set(existing.map(LocaleCode.normalized))
            return locales.filter { !normalized.contains(LocaleCode.normalized($0)) }
        }
        for product in catalog.products {
            if let state = product.state, removedStates.contains(state) { continue }
            let absent = missing(product.localizations.map(\.locale))
            guard !absent.isEmpty else { continue }
            findings.append(Finding(
                code: .missingLocalization,
                severity: severity,
                subject: product.productID,
                message: "No localization for \(list(absent)).",
                values: [SourceValue(catalog.source, product.localizations.isEmpty ? "none" : product.localizations.map(\.locale).joined(separator: ", "))],
                suggestion: catalog.source == .appStoreConnect
                    ? "Add a display name and description for \(list(absent)) on the product page in App Store Connect."
                    : "Add the localizations in Xcode's StoreKit editor."
            ))
        }
        for group in catalog.groups where catalog.source == .appStoreConnect {
            let absent = missing(group.localizations.map(\.locale))
            guard !absent.isEmpty else { continue }
            findings.append(Finding(
                code: .missingLocalization,
                severity: severity,
                subject: "group \(group.referenceName)",
                message: "The subscription group has no localization for \(list(absent)).",
                values: [SourceValue(catalog.source, group.localizations.isEmpty ? "none" : group.localizations.map(\.locale).joined(separator: ", "))],
                suggestion: "Add the group display name for \(list(absent)) under App Store Localization on the group page in App Store Connect."
            ))
        }
        return findings
    }

    private static func duplicates(_ catalog: Catalog) -> [Finding] {
        var findings: [Finding] = []
        var byName: [String: [String]] = [:]
        for product in catalog.products {
            guard let name = product.referenceName?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            byName[name, default: []].append(product.productID)
        }
        for (name, ids) in byName where ids.count > 1 {
            findings.append(Finding(
                code: .duplicateReferenceName,
                severity: .warning,
                subject: "\"\(name)\" in \(catalog.source.displayName)",
                message: "\(ids.count) products share the reference name \"\(name)\".",
                values: [SourceValue(catalog.source, ids.sorted().joined(separator: ", "))],
                suggestion: "Rename all but one, so each reference name says what is sold."
            ))
        }
        var groupNames: [String: Int] = [:]
        for group in catalog.groups {
            groupNames[group.referenceName, default: 0] += 1
        }
        for (name, count) in groupNames where count > 1 {
            findings.append(Finding(
                code: .duplicateReferenceName,
                severity: .warning,
                subject: "group \"\(name)\" in \(catalog.source.displayName)",
                message: "\(count) subscription groups share the reference name \"\(name)\".",
                values: [SourceValue(catalog.source, "\(count) groups")],
                suggestion: "Rename the groups so each one can be told apart."
            ))
        }
        return findings
    }

    private static func entitlementFindings(_ revenueCat: Catalog) -> [Finding] {
        revenueCat.products
            .filter { $0.entitlements.isEmpty && $0.kind != .consumable }
            .map { product in
                Finding(
                    code: .productWithoutEntitlement,
                    severity: .warning,
                    subject: product.productID,
                    message: "Not attached to any active entitlement, so buying it unlocks nothing.",
                    values: [SourceValue(.revenueCat, revenueCat.entitlements.isEmpty ? "no entitlements in the project" : "entitlements: \(revenueCat.entitlements.map(\.lookupKey).joined(separator: ", "))")],
                    suggestion: "Attach it to the entitlement it should unlock, or archive it in RevenueCat if it is retired."
                )
            }
    }

    private static func packageFindings(_ revenueCat: Catalog, asc: Catalog?, storeKit: Catalog?) -> [Finding] {
        var findings: [Finding] = []
        for offering in revenueCat.offerings {
            for package in offering.packages {
                let subject = "offering \(offering.lookupKey) package \(package.lookupKey)"
                let current = offering.isCurrent ? " of the current offering" : ""
                if package.appStoreProductIDs.isEmpty {
                    findings.append(Finding(
                        code: .packageMissingProduct,
                        severity: .warning,
                        subject: subject,
                        message: "The package\(current) has no App Store product, so it is empty on iOS.",
                        values: [SourceValue(.revenueCat, package.otherStoreProductCount > 0 ? "only products of other stores" : "no products")],
                        suggestion: "Attach the App Store product to this package in RevenueCat, or remove the package if it is not sold on iOS."
                    ))
                    continue
                }
                for productID in package.appStoreProductIDs {
                    if let asc, asc.product(productID) == nil {
                        findings.append(Finding(
                            code: .packageMissingProduct,
                            severity: .error,
                            subject: "\(subject) \(productID)",
                            message: "The package\(current) points to a product that App Store Connect does not have; the SDK drops it.",
                            values: [SourceValue(.revenueCat, productID), SourceValue(.appStoreConnect, "missing")],
                            suggestion: "Create \(productID) in App Store Connect, or attach an existing product to the package."
                        ))
                    } else if asc == nil, let storeKit, storeKit.product(productID) == nil {
                        findings.append(Finding(
                            code: .packageMissingProduct,
                            severity: .warning,
                            subject: "\(subject) \(productID)",
                            message: "The package\(current) points to a product that \(storeKit.label) does not have, so it is empty in StoreKit Testing.",
                            values: [SourceValue(.revenueCat, productID), SourceValue(.storeKit, "missing")],
                            suggestion: "Add \(productID) to \(storeKit.label), or check the product ID in RevenueCat."
                        ))
                    }
                }
            }
        }
        return findings
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}

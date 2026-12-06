import Foundation
import Testing
@testable import SubscriptionAudit

@Suite struct AuditorTests {
    func exampleReport(locales: [String] = ["en-US", "de-DE", "tr"], minimumSeverity: Severity = .info) async throws -> AuditReport {
        let catalogs = [try fernlyStoreKit().catalog(), try await fernlyAppStoreConnect(), try await fernlyRevenueCat()]
        return Auditor.audit(catalogs, territory: "USA", locales: locales, minimumSeverity: minimumSeverity)
    }

    @Test func exampleProducesEveryExpectedFinding() async throws {
        let report = try await exampleReport()
        let ids = report.findings.map(\.id)
        #expect(ids == [
            "missing_in_app_store_connect:com.example.fernly.pro.monthly.2023",
            "missing_in_app_store_connect:com.example.fernly.pro.weekly",
            "package_missing_product:offering winback package $rc_monthly com.example.fernly.pro.monthly.2023",
            "type_mismatch:com.example.fernly.tip.small",
            "duration_mismatch:com.example.fernly.pro.quarterly",
            "duration_mismatch:com.example.fernly.pro.yearly",
            "blocked_state:com.example.fernly.tip.small",
            "missing_in_storekit:com.example.fernly.pro.quarterly",
            "missing_in_revenuecat:com.example.fernly.tip.small",
            "product_without_entitlement:com.example.fernly.pro.monthly.2023",
            "product_without_entitlement:com.example.fernly.pro.quarterly",
            "package_missing_product:offering winback package $rc_six_month",
            "intro_offer_mismatch:com.example.fernly.pro.monthly",
            "trial_length_mismatch:com.example.fernly.pro.yearly",
            "price_mismatch:com.example.fernly.pro.yearly",
            "missing_localization:com.example.fernly.pro.monthly",
            "missing_localization:com.example.fernly.pro.quarterly",
            "missing_localization:group Fernly Pro",
            "blocked_state:com.example.fernly.pro.quarterly",
            "duplicate_reference_name:\"Pro Monthly\" in .storekit"
        ])
        #expect(report.errors == 7)
        #expect(report.warnings == 13)
        #expect(report.infos == 0)
        #expect(report.hasErrors)
        #expect(report.sources.map(\.source) == [.appStoreConnect, .storeKit, .revenueCat])
    }

    @Test func findingsShowEverySourceSideBySide() async throws {
        let report = try await exampleReport()
        let trial = try #require(report.findings.first { $0.code == .trialLengthMismatch })
        #expect(trial.values == [SourceValue(.appStoreConnect, "P1W"), SourceValue(.storeKit, "P2W"), SourceValue(.revenueCat, "P1W")])
        let duration = try #require(report.findings.first { $0.id == "duration_mismatch:com.example.fernly.pro.yearly" })
        #expect(duration.values == [SourceValue(.appStoreConnect, "P1Y"), SourceValue(.storeKit, "P6M"), SourceValue(.revenueCat, "P1Y")])
        #expect(duration.suggestion == "App Store Connect has P1Y. Set the same period in Fernly.storekit.")
        let price = try #require(report.findings.first { $0.code == .priceMismatch })
        #expect(price.values == [SourceValue(.appStoreConnect, "39.99 USD"), SourceValue(.storeKit, "34.99")])
        let type = try #require(report.findings.first { $0.code == .typeMismatch })
        #expect(type.values == [SourceValue(.appStoreConnect, "consumable"), SourceValue(.storeKit, "non-consumable")])
        #expect(type.suggestion == "App Store Connect decides the type: make it a consumable in Fernly.storekit.")
        let missing = try #require(report.findings.first { $0.id == "missing_in_app_store_connect:com.example.fernly.pro.weekly" })
        #expect(missing.values == [SourceValue(.appStoreConnect, "missing"), SourceValue(.storeKit, "present"), SourceValue(.revenueCat, "missing")])
    }

    @Test func minimumSeverityHidesLowerFindings() async throws {
        let report = try await exampleReport(minimumSeverity: .error)
        #expect(report.findings.count == 7)
        #expect(report.findings.allSatisfy { $0.severity == .error })
        #expect(report.hiddenBelowSeverity == 13)
        #expect(ReportText.render(report).hasSuffix("7 errors, 0 warnings, 0 info (13 below the minimum severity not shown)"))
    }

    @Test func withoutLocalesTheLocalizationCheckIsSkipped() async throws {
        let report = try await exampleReport(locales: [])
        #expect(!report.findings.contains { $0.code == .missingLocalization })
        #expect(ReportText.render(report).contains("Locales: not given, localization check skipped"))
    }

    @Test func pricesAreNotComparedAcrossStorefronts() {
        let asc = catalog(.appStoreConnect, storefront: "DEU", [CatalogProduct(productID: "p", kind: .nonConsumable, price: ProductPrice(amount: "4.99", currency: "EUR", territory: "DEU"))])
        let file = catalog(.storeKit, label: "A.storekit", storefront: "USA", [CatalogProduct(productID: "p", kind: .nonConsumable, price: ProductPrice(amount: "3.99"))])
        let report = Auditor.audit([asc, file], territory: "DEU")
        #expect(report.findings.map(\.code) == [.storefrontMismatch])
        #expect(report.findings.first?.severity == .info)
        let same = Auditor.audit([asc, catalog(.storeKit, storefront: "DEU", [CatalogProduct(productID: "p", kind: .nonConsumable, price: ProductPrice(amount: "4.990"))])], territory: "DEU")
        #expect(same.findings.isEmpty)
    }

    @Test func storeKitFileWithoutStorefrontCountsAsUSA() {
        let asc = catalog(.appStoreConnect, [CatalogProduct(productID: "p", kind: .nonConsumable, price: ProductPrice(amount: "1.99", currency: "USD", territory: "USA"))])
        let file = catalog(.storeKit, [CatalogProduct(productID: "p", kind: .nonConsumable, price: ProductPrice(amount: "0.99"))])
        #expect(Auditor.audit([asc, file], territory: "USA").findings.map(\.code) == [.priceMismatch])
    }

    @Test(arguments: [
        ("DEVELOPER_ACTION_NEEDED", Severity.error),
        ("REJECTED", .error),
        ("MISSING_METADATA", .warning),
        ("WAITING_FOR_UPLOAD", .warning),
        ("REMOVED_FROM_SALE", .warning),
        ("DEVELOPER_REMOVED_FROM_SALE", .warning),
        ("READY_TO_SUBMIT", .info)
    ])
    func blockingStatesHaveASeverity(state: String, severity: Severity) {
        let report = Auditor.audit([catalog(.appStoreConnect, [CatalogProduct(productID: "p", kind: .nonConsumable, state: state)])], territory: "USA")
        #expect(report.findings.map(\.code) == [.blockedState])
        #expect(report.findings.first?.severity == severity)
    }

    @Test(arguments: ["APPROVED", "WAITING_FOR_REVIEW", "IN_REVIEW", "PENDING_BINARY_APPROVAL", "PROCESSING_CONTENT"])
    func sellableStatesAreQuiet(state: String) {
        let report = Auditor.audit([catalog(.appStoreConnect, [CatalogProduct(productID: "p", kind: .nonConsumable, state: state)])], territory: "USA")
        #expect(report.findings.isEmpty)
    }

    @Test func rejectedGroupLocalizationIsAnError() {
        let group = SubscriptionGroupInfo(id: "1", referenceName: "Pro", localizations: [GroupLocalization(locale: "en-US", name: "Pro", state: "REJECTED")])
        let report = Auditor.audit([catalog(.appStoreConnect, [], groups: [group])], territory: "USA")
        #expect(report.findings.map(\.id) == ["blocked_state:group Pro en-US"])
        #expect(report.findings.first?.severity == .error)
    }

    @Test func productsRemovedFromSaleAreOnlyInfoWhenMissingElsewhere() {
        let asc = catalog(.appStoreConnect, [CatalogProduct(productID: "old", kind: .nonConsumable, state: "DEVELOPER_REMOVED_FROM_SALE")])
        let file = catalog(.storeKit, [])
        let report = Auditor.audit([asc, file], territory: "USA", locales: ["en-US"])
        #expect(report.findings.map(\.id) == ["blocked_state:old", "missing_in_storekit:old"])
        #expect(report.findings.last?.severity == .info)
    }

    @Test func localesMatchAcrossSeparatorsAndStoreKitIsCheckedWithoutAppStoreConnect() {
        let file = catalog(.storeKit, [CatalogProduct(productID: "p", localizations: [ProductLocalization(locale: "en_US")])])
        let report = Auditor.audit([file], territory: "USA", locales: ["en-US", "fr-FR"])
        #expect(report.findings.map(\.id) == ["missing_localization:p"])
        #expect(report.findings.first?.severity == .info)
        #expect(report.findings.first?.message == "No localization for fr-FR.")
    }

    @Test func introductoryOfferDifferencesAreClassified() {
        func audit(_ asc: IntroductoryOffer?, _ file: IntroductoryOffer?) -> [FindingCode] {
            let a = catalog(.appStoreConnect, [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1M"), introductoryOffer: asc)])
            let f = catalog(.storeKit, [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1M"), introductoryOffer: file)])
            return Auditor.audit([a, f], territory: "USA").findings.map(\.code)
        }
        let week = IntroductoryOffer(mode: .freeTrial, period: period("P1W"))
        #expect(audit(nil, nil) == [])
        #expect(audit(week, IntroductoryOffer(mode: .freeTrial, period: period("P7D"))) == [])
        #expect(audit(week, nil) == [.introOfferMismatch])
        #expect(audit(week, IntroductoryOffer(mode: .freeTrial, period: period("P1M"))) == [.trialLengthMismatch])
        #expect(audit(week, IntroductoryOffer(mode: .payUpFront, period: period("P1W"), price: "0.99")) == [.introOfferMismatch])
        #expect(audit(
            IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 3, price: "0.99"),
            IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 2, price: "0.99")
        ) == [.introOfferMismatch])
        #expect(audit(
            IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 3, price: "0.99"),
            IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 3, price: "1.99")
        ) == [.introOfferMismatch])
        #expect(audit(
            IntroductoryOffer(mode: .payUpFront, period: period("P3M"), price: "9.99"),
            IntroductoryOffer(mode: .payUpFront, period: period("P3M"))
        ) == [.introOfferMismatch])
        #expect(audit(
            IntroductoryOffer(mode: .payUpFront, period: period("P3M"), price: "9.990"),
            IntroductoryOffer(mode: .payUpFront, period: period("P3M"), price: "9.99")
        ) == [])
    }

    @Test func offerPriceDifferencesShowBothOffers() throws {
        let a = catalog(.appStoreConnect, [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1Y"), introductoryOffer: IntroductoryOffer(mode: .payUpFront, period: period("P3M"), price: "9.99"))])
        let f = catalog(.storeKit, label: "A.storekit", [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1Y"), introductoryOffer: IntroductoryOffer(mode: .payUpFront, period: period("P3M"), price: "4.99"))])
        let finding = try #require(Auditor.audit([a, f], territory: "USA").findings.first)
        #expect(finding.values == [SourceValue(.appStoreConnect, "pay up front P3M at 9.99"), SourceValue(.storeKit, "pay up front P3M at 4.99")])
    }

    @Test func offersAreNotComparedAcrossStorefronts() {
        let a = catalog(.appStoreConnect, storefront: "DEU", [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1M"), introductoryOffer: IntroductoryOffer(mode: .freeTrial, period: period("P1W")))])
        let f = catalog(.storeKit, label: "A.storekit", storefront: "USA", [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1M"))])
        let report = Auditor.audit([a, f], territory: "DEU")
        #expect(report.findings.map(\.code) == [.storefrontMismatch])
        #expect(report.findings.first?.message == "Prices and introductory offers were not compared: the file's storefront is USA and the audit territory is DEU.")
        #expect(Auditor.audit([a, catalog(.storeKit, storefront: "DEU", f.products)], territory: "DEU").findings.map(\.code) == [.introOfferMismatch])
    }

    @Test func archivedRevenueCatProductsAreNamedAsArchived() {
        let asc = catalog(.appStoreConnect, [
            CatalogProduct(productID: "old", kind: .nonConsumable),
            CatalogProduct(productID: "retired", kind: .nonConsumable, state: "DEVELOPER_REMOVED_FROM_SALE"),
            CatalogProduct(productID: "pro", kind: .nonConsumable)
        ])
        let rc = Catalog(source: .revenueCat, label: "project p", products: [CatalogProduct(productID: "pro", kind: .nonConsumable, entitlements: ["pro"])],
                         entitlements: [EntitlementInfo(id: "e", lookupKey: "pro", productIDs: ["pro"])], archivedProductIDs: ["old", "retired"])
        let findings = Auditor.audit([asc, rc], territory: "USA").findings.filter { $0.code == .missingInRevenueCat }
        #expect(findings.map(\.subject) == ["old", "retired"])
        #expect(findings.map(\.severity) == [.warning, .info])
        #expect(findings.first?.message == "Archived in RevenueCat (project p), but App Store Connect still has it.")
        #expect(findings.first?.values == [SourceValue(.appStoreConnect, "present"), SourceValue(.revenueCat, "archived")])
        #expect(findings.first?.suggestion == "Unarchive it in RevenueCat if it is still sold; if it is retired, remove it from sale in App Store Connect.")
        #expect(findings.last?.message == "Archived in RevenueCat (project p) and removed from sale in App Store Connect.")
    }

    @Test func revenueCatTrialIsComparedWithAppStoreConnect() {
        let asc = catalog(.appStoreConnect, [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1Y"))])
        let rc = catalog(.revenueCat, [CatalogProduct(productID: "s", kind: .autoRenewable, period: period("P1Y"), introductoryOffer: IntroductoryOffer(mode: .freeTrial, period: period("P3D")), entitlements: ["pro"])], entitlements: [EntitlementInfo(id: "e", lookupKey: "pro", productIDs: ["s"])])
        let report = Auditor.audit([asc, rc], territory: "USA")
        #expect(report.findings.map(\.code) == [.trialLengthMismatch])
        #expect(report.findings.first?.values == [SourceValue(.appStoreConnect, "no free trial"), SourceValue(.revenueCat, "P3D")])
    }

    @Test func consumablesNeedNoEntitlement() {
        let rc = catalog(.revenueCat, [
            CatalogProduct(productID: "coins", kind: .consumable),
            CatalogProduct(productID: "pro", kind: .nonConsumable)
        ])
        let report = Auditor.audit([rc], territory: "USA")
        #expect(report.findings.map(\.id) == ["product_without_entitlement:pro"])
    }

    @Test func packagesAreCheckedAgainstTheStoreKitFileWithoutAppStoreConnect() {
        let rc = catalog(.revenueCat, [CatalogProduct(productID: "a", kind: .nonConsumable, entitlements: ["pro"])], offerings: [
            OfferingInfo(id: "o", lookupKey: "default", isCurrent: true, packages: [PackageInfo(id: "p", lookupKey: "$rc_lifetime", appStoreProductIDs: ["a"])])
        ])
        let file = catalog(.storeKit, label: "A.storekit", [])
        let report = Auditor.audit([file, rc], territory: "USA")
        #expect(report.findings.map(\.id) == [
            "missing_in_storekit:a",
            "package_missing_product:offering default package $rc_lifetime a"
        ])
        #expect(report.findings.last?.message == "The package of the current offering points to a product that A.storekit does not have, so it is empty in StoreKit Testing.")
    }

    @Test func duplicateGroupNamesAreReported() {
        let groups = [SubscriptionGroupInfo(id: "1", referenceName: "Pro"), SubscriptionGroupInfo(id: "2", referenceName: "Pro")]
        let report = Auditor.audit([catalog(.appStoreConnect, [], groups: groups)], territory: "USA")
        #expect(report.findings.map(\.id) == ["duplicate_reference_name:group \"Pro\" in App Store Connect"])
    }

    @Test func emptyRevenueCatProjectDoesNotReportEveryProductAsMissing() {
        let asc = catalog(.appStoreConnect, [CatalogProduct(productID: "p", kind: .nonConsumable)])
        let rc = catalog(.revenueCat, [])
        #expect(Auditor.audit([asc, rc], territory: "USA").findings.isEmpty)
    }

    @Test func textReportListsSourcesFindingsAndTotals() async throws {
        let text = ReportText.render(try await exampleReport(minimumSeverity: .error))
        #expect(text.hasPrefix("""
        Sources
          App Store Connect  app 1234567890, 5 products, 1 subscription group, prices in USA
          .storekit          Fernly.storekit, 5 products, storefront USA
          RevenueCat         project proj1a2b3c4d, 5 products, 1 entitlement, 2 offerings
                             note: 1 product of other stores or apps left out
        Locales: en-US, de-DE, tr
        """))
        #expect(text.contains("""
        error   type_mismatch  com.example.fernly.tip.small
                The product type differs.
                App Store Connect  consumable
                .storekit          non-consumable
                fix: App Store Connect decides the type: make it a consumable in Fernly.storekit.
        """))
    }

    @Test func reportEncodesAsJSON() async throws {
        let report = try await exampleReport()
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(AuditReport.self, from: data)
        #expect(decoded == report)
        let value = try JSONDocument(data: data).value
        #expect(value["findings"]?.arrayValue?.first?["code"]?.stringValue == "missing_in_app_store_connect")
        #expect(value["findings"]?.arrayValue?.first?["values"]?.arrayValue?.first?["source"]?.stringValue == "app_store_connect")
    }
}

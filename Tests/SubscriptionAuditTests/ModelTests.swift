import Foundation
import Testing
@testable import SubscriptionAudit

@Suite struct SubscriptionPeriodTests {
    @Test(arguments: [
        ("P1W", "P1W"), ("P7D", "P1W"), ("P14D", "P2W"), ("P3D", "P3D"),
        ("P12M", "P1Y"), ("P6M", "P6M"), ("P1Y", "P1Y"), ("p1m", "P1M")
    ])
    func isoPeriodsAreNormalized(input: String, expected: String) {
        #expect(SubscriptionPeriod(iso8601: input)?.iso8601 == expected)
    }

    @Test(arguments: ["", "P", "1M", "P0M", "PT1H", "P1X", "P-1M", "P1M2D", "P10000D", "P99999999999999999D"])
    func invalidPeriodsAreRejected(input: String) {
        #expect(SubscriptionPeriod(iso8601: input) == nil)
    }

    @Test(arguments: [
        ("THREE_DAYS", "P3D"), ("ONE_WEEK", "P1W"), ("TWO_WEEKS", "P2W"), ("ONE_MONTH", "P1M"),
        ("TWO_MONTHS", "P2M"), ("THREE_MONTHS", "P3M"), ("SIX_MONTHS", "P6M"), ("ONE_YEAR", "P1Y")
    ])
    func appStoreConnectNamesMapToPeriods(name: String, expected: String) {
        #expect(SubscriptionPeriod(appStoreConnect: name)?.iso8601 == expected)
    }

    @Test func equalLengthsCompareEqual() {
        #expect(period("P7D") == period("P1W"))
        #expect(period("P1W").multiplied(by: 2) == period("P14D"))
        #expect(period("P12M") == period("P1Y"))
        #expect(period("P4W") != period("P1M"))
    }

    @Test func offersDescribeThemselves() {
        #expect(IntroductoryOffer(mode: .freeTrial, period: period("P1W")).description == "free trial P1W")
        #expect(IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 3, price: "0.99").description == "pay as you go 3 x P1M at 0.99")
        #expect(IntroductoryOffer(mode: .payUpFront, period: period("P3M"), price: "9.99").description == "pay up front P3M at 9.99")
    }

    @Test func localeCodesCompareAcrossSeparators() {
        #expect(LocaleCode.normalized("en_US") == LocaleCode.normalized("en-US"))
        #expect(LocaleCode.storeKit("de-DE") == "de_DE")
        #expect(LocaleCode.normalized("tr") != LocaleCode.normalized("tr-TR"))
    }

    @Test func everyFindingCodeHasAnExplanation() {
        for code in FindingCode.allCases {
            let explanation = code.explanation
            #expect(explanation.code == code)
            #expect(!explanation.title.isEmpty)
            #expect(!explanation.whyItMatters.isEmpty)
            #expect(!explanation.howToFix.isEmpty)
            #expect(explanation.text.hasPrefix("\(code.rawValue): "))
        }
    }
}

@Suite struct StoreKitConfigurationTests {
    @Test func exampleFileBecomesACatalog() throws {
        let configuration = try fernlyStoreKit()
        let catalog = configuration.catalog()
        #expect(catalog.source == .storeKit)
        #expect(catalog.label == "Fernly.storekit")
        #expect(catalog.storefront == "USA")
        #expect(catalog.products.map(\.productID) == [
            "com.example.fernly.lifetime",
            "com.example.fernly.pro.monthly",
            "com.example.fernly.pro.weekly",
            "com.example.fernly.pro.yearly",
            "com.example.fernly.tip.small"
        ])
        let yearly = try #require(catalog.product("com.example.fernly.pro.yearly"))
        #expect(yearly.kind == .autoRenewable)
        #expect(yearly.period == period("P6M"))
        #expect(yearly.groupName == "Fernly Pro")
        #expect(yearly.groupLevel == 1)
        #expect(yearly.price?.amount == "34.99")
        #expect(yearly.introductoryOffer == IntroductoryOffer(mode: .freeTrial, period: period("P2W")))
        #expect(catalog.product("com.example.fernly.tip.small")?.kind == .nonConsumable)
        #expect(catalog.product("com.example.fernly.pro.monthly")?.localizations.map(\.locale) == ["en_US", "de_DE"])
        #expect(catalog.groups.map(\.referenceName) == ["Fernly Pro"])
    }

    @Test func versionThreeFilesUseGroupNumber() throws {
        let configuration = try StoreKitConfiguration(path: Paths.fixtures.appendingPathComponent("Version3.storekit").path)
        #expect(configuration.majorVersion == 3)
        #expect(configuration.storefront == nil)
        #expect(configuration.effectiveStorefront == "USA")
        #expect(configuration.catalog().products.first?.groupLevel == 2)
    }

    @Test func offerModesAreRead() {
        let paid = JSONValue.object(JSONObject(sorted: [
            "displayPrice": .string("0.99"), "numberOfPeriods": .integer(3), "paymentMode": .string("payAsYouGo"), "subscriptionPeriod": .string("P1M")
        ]))
        #expect(StoreKitConfiguration.offer(paid) == IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 3, price: "0.99"))
        let upfront = JSONValue.object(JSONObject(sorted: ["displayPrice": .string("9.99"), "paymentMode": .string("payUpFront"), "subscriptionPeriod": .string("P3M")]))
        #expect(StoreKitConfiguration.offer(upfront)?.mode == .payUpFront)
        #expect(StoreKitConfiguration.offer(.null) == nil)
        #expect(StoreKitConfiguration.offer(.object(JSONObject(sorted: ["paymentMode": .string("other"), "subscriptionPeriod": .string("P1M")]))) == nil)
    }

    @Test(arguments: ["0", "121", "9223372036854775807"])
    func offerPeriodCountsOutsideTheRangeAreRefused(count: String) throws {
        let text = try String(contentsOf: Paths.storeKit, encoding: .utf8)
            .replacingOccurrences(of: "\"internalID\" : \"C4A81F02\",", with: "\"internalID\" : \"C4A81F02\",\n            \"numberOfPeriods\" : \(count),")
        #expect(throws: AuditError.storeKitFile(path: "a.storekit", reason: "com.example.fernly.pro.yearly: the introductory offer's numberOfPeriods is \(count); it must be 1 to 120")) {
            try StoreKitConfiguration(text: text, path: "a.storekit")
        }
        let accepted = text.replacingOccurrences(of: "\"numberOfPeriods\" : \(count),", with: "\"numberOfPeriods\" : 120,")
        #expect(try StoreKitConfiguration(text: accepted, path: "a.storekit").catalog().product("com.example.fernly.pro.yearly")?.introductoryOffer?.totalDuration == period("P240W"))
    }

    @Test func otherFilesAreRefused() throws {
        #expect(throws: AuditError.storeKitFile(path: "/tmp/products.json", reason: "not a .storekit file")) {
            try StoreKitConfiguration(path: "/tmp/products.json")
        }
        #expect(throws: AuditError.storeKitFile(path: "a.storekit", reason: "not a StoreKit configuration file: it has no products, nonRenewingSubscriptions or subscriptionGroups")) {
            try StoreKitConfiguration(text: "{\"version\": {}}", path: "a.storekit")
        }
        #expect(throws: AuditError.storeKitFile(path: "a.storekit", reason: "invalid JSON at line 1, column 2: expected a string key")) {
            try StoreKitConfiguration(text: "{,}", path: "a.storekit")
        }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).storekit").path
        #expect(throws: AuditError.storeKitFile(path: missing, reason: "cannot read the file")) {
            try StoreKitConfiguration(path: missing)
        }
    }
}

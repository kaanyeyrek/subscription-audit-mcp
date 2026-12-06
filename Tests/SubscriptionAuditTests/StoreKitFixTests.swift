import Foundation
import Testing
@testable import SubscriptionAudit

@Suite struct StoreKitFixTests {
    @Test func planMatchesTheFileToAppStoreConnect() async throws {
        let plan = StoreKitFixer.plan(configuration: try fernlyStoreKit(), appStoreConnect: try await fernlyAppStoreConnect())
        #expect(plan.changes == [
            "com.example.fernly.lifetime: de-DE localization added",
            "com.example.fernly.lifetime: en-US description updated",
            "com.example.fernly.lifetime: tr localization added",
            "com.example.fernly.pro.monthly: introductoryOffer free trial P3D -> none",
            "com.example.fernly.pro.quarterly: added to group Fernly Pro; no App Store Connect price for USA, set displayPrice in Xcode",
            "com.example.fernly.pro.yearly: displayPrice 34.99 -> 39.99",
            "com.example.fernly.pro.yearly: de-DE localization added",
            "com.example.fernly.pro.yearly: tr localization added",
            "com.example.fernly.pro.yearly: recurringSubscriptionPeriod \"P6M\" -> \"P1Y\"",
            "com.example.fernly.pro.yearly: introductoryOffer free trial P2W -> free trial P1W",
            "com.example.fernly.tip.small: de-DE localization added",
            "com.example.fernly.tip.small: tr localization added",
            "com.example.fernly.tip.small: type \"NonConsumable\" -> \"Consumable\"",
            "group Fernly Pro: de-DE localization added"
        ])
        #expect(plan.skipped == ["com.example.fernly.pro.weekly: not in App Store Connect, left as it is"])
        #expect(plan.diff.hasPrefix("--- a/Fernly.storekit\n+++ b/Fernly.storekit\n@@ -18,9 +18,19 @@\n"))
        #expect(plan.diff.contains("-          \"recurringSubscriptionPeriod\" : \"P6M\",\n+          \"recurringSubscriptionPeriod\" : \"P1Y\",\n"))
        #expect(plan.diff.contains("-          \"displayPrice\" : \"34.99\",\n+          \"displayPrice\" : \"39.99\",\n"))
        #expect(plan.diff.contains("+          \"introductoryOffer\" : null,\n"))
        #expect(!plan.diff.contains("policyURL"))
        #expect(plan.token?.count == 20)
    }

    @Test func updatedFileIsValidAndConverges() async throws {
        let asc = try await fernlyAppStoreConnect()
        let plan = StoreKitFixer.plan(configuration: try fernlyStoreKit(), appStoreConnect: asc)
        let updated = try StoreKitConfiguration(text: plan.updatedText, path: "/tmp/Fernly.storekit")
        let catalog = updated.catalog()
        let quarterly = try #require(catalog.product("com.example.fernly.pro.quarterly"))
        #expect(quarterly.kind == .autoRenewable)
        #expect(quarterly.period == period("P3M"))
        #expect(quarterly.groupLevel == 3)
        #expect(quarterly.sourceID == "6740000003")
        #expect(catalog.product("com.example.fernly.pro.yearly")?.introductoryOffer == IntroductoryOffer(mode: .freeTrial, period: period("P1W")))
        #expect(catalog.product("com.example.fernly.tip.small")?.kind == .consumable)
        #expect(updated.document.value["subscriptionGroups"]?.arrayValue?.first?["subscriptions"]?.arrayValue?.last?["subscriptionGroupID"]?.stringValue == "A1B2C3D4")

        let second = StoreKitFixer.plan(configuration: updated, appStoreConnect: asc)
        #expect(second.changes.isEmpty)
        #expect(second.diff.isEmpty)
        #expect(second.token == nil)
        #expect(second.summary.hasPrefix("Fernly.storekit already matches App Store Connect. Nothing to write."))

        let report = Auditor.audit([catalog, asc], territory: "USA")
        #expect(report.findings.map(\.id) == [
            "missing_in_app_store_connect:com.example.fernly.pro.weekly",
            "blocked_state:com.example.fernly.tip.small",
            "blocked_state:com.example.fernly.pro.quarterly",
            "duplicate_reference_name:\"Pro Monthly\" in .storekit"
        ])
    }

    @Test func tokenDependsOnTheFileAndTheChange() async throws {
        let asc = try await fernlyAppStoreConnect()
        let first = StoreKitFixer.plan(configuration: try fernlyStoreKit(), appStoreConnect: asc)
        let again = StoreKitFixer.plan(configuration: try fernlyStoreKit(), appStoreConnect: asc)
        #expect(first.token == again.token)
        let text = try String(contentsOf: Paths.storeKit, encoding: .utf8).replacingOccurrences(of: "\"34.99\"", with: "\"35.99\"")
        let edited = StoreKitFixer.plan(configuration: try StoreKitConfiguration(text: text, path: Paths.storeKit.path), appStoreConnect: asc)
        #expect(edited.token != first.token)
        var otherASC = asc
        otherASC.products.removeAll { $0.productID == "com.example.fernly.pro.quarterly" }
        #expect(StoreKitFixer.plan(configuration: try fernlyStoreKit(), appStoreConnect: otherASC).token != first.token)
    }

    @Test func applyWritesThePreviewedTextOnlyWhenTheFileIsUnchanged() async throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let asc = try await fernlyAppStoreConnect()
        let plan = StoreKitFixer.plan(configuration: try StoreKitConfiguration(path: copy.path), appStoreConnect: asc)
        try StoreKitFixer.apply(plan)
        #expect(try String(contentsOf: copy, encoding: .utf8) == plan.updatedText)

        #expect(throws: AuditError.fix("\(copy.path) changed after the preview. Run the preview again and review the new diff.")) {
            try StoreKitFixer.apply(plan)
        }
        let unchanged = StoreKitFixer.plan(configuration: try StoreKitConfiguration(path: copy.path), appStoreConnect: asc)
        #expect(throws: AuditError.fix("the plan has no changes")) {
            try StoreKitFixer.apply(unchanged)
        }
    }

    @Test func aSymlinkedFileIsWrittenThroughTheLink() async throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let link = copy.deletingLastPathComponent().appendingPathComponent("Link.storekit")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: copy)
        let plan = StoreKitFixer.plan(configuration: try StoreKitConfiguration(path: link.path), appStoreConnect: try await fernlyAppStoreConnect())
        try StoreKitFixer.apply(plan)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == copy.path)
        #expect(try String(contentsOf: copy, encoding: .utf8) == plan.updatedText)
    }

    @Test func pricesAreLeftAloneForAnotherTerritory() async throws {
        var asc = try await fernlyAppStoreConnect()
        asc.storefront = "DEU"
        let plan = StoreKitFixer.plan(configuration: try fernlyStoreKit(), appStoreConnect: asc)
        #expect(!plan.changes.contains { $0.contains("displayPrice") && !$0.contains("added") })
        #expect(!plan.changes.contains { $0.contains("introductoryOffer") })
        #expect(!plan.diff.contains("\"subscriptionPeriod\" : \"P1W\""))
        #expect(plan.skipped.first == "prices and introductory offers: App Store Connect values are for DEU and the file's storefront is USA")
    }

    @Test func applyRefusesAReadOnlyFile() async throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path)
        let original = try String(contentsOf: copy, encoding: .utf8)
        let plan = StoreKitFixer.plan(configuration: try StoreKitConfiguration(path: copy.path), appStoreConnect: try await fernlyAppStoreConnect())
        #expect(throws: AuditError.fix("\(copy.path) is read-only, so it was not changed. Make it writable if the change should be written.")) {
            try StoreKitFixer.apply(plan)
        }
        #expect(try String(contentsOf: copy, encoding: .utf8) == original)
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o444)
    }

    @Test func versionThreeFilesKeepTheirKeysAndStyle() throws {
        let configuration = try StoreKitConfiguration(path: Paths.fixtures.appendingPathComponent("Version3.storekit").path)
        let asc = catalog(.appStoreConnect, storefront: "USA", [
            CatalogProduct(productID: "com.example.fernly.pro.monthly", referenceName: "Pro Monthly", kind: .autoRenewable, groupName: "Fernly Pro", groupID: "21000001", groupLevel: 1, period: period("P1M"), price: ProductPrice(amount: "4.99")),
            CatalogProduct(productID: "com.example.fernly.pro.yearly", referenceName: "Pro Yearly", kind: .autoRenewable, groupName: "Fernly Pro", groupID: "21000001", groupLevel: 2, period: period("P1Y"),
                           introductoryOffer: IntroductoryOffer(mode: .payAsYouGo, period: period("P1M"), numberOfPeriods: 3, price: "0.99"), price: ProductPrice(amount: "39.99"), sourceID: "6740000002")
        ])
        let plan = StoreKitFixer.plan(configuration: configuration, appStoreConnect: asc)
        #expect(plan.changes == [
            "com.example.fernly.pro.monthly: groupNumber 2 -> 1",
            "com.example.fernly.pro.yearly: added to group Fernly Pro"
        ])
        #expect(!plan.updatedText.contains("groupLevel"))
        let updated = try JSONDocument(text: plan.updatedText)
        let added = try #require(updated.value["subscriptionGroups"]?.arrayValue?.first?["subscriptions"]?.arrayValue?.last?.objectValue)
        #expect(added.keys == [
            "adHocOffers", "codeOffers", "displayPrice", "familyShareable", "groupNumber", "internalID", "introductoryOffer",
            "localizations", "productID", "recurringSubscriptionPeriod", "referenceName", "subscriptionGroupID", "type"
        ])
        #expect(added["subscriptionGroupID"]?.stringValue == "9A8B7C6D")
        #expect(added["introductoryOffer"]?["paymentMode"]?.stringValue == "payAsYouGo")
        #expect(added["introductoryOffer"]?["numberOfPeriods"]?.intValue == 3)
        #expect(added["introductoryOffer"]?["displayPrice"]?.stringValue == "0.99")
        #expect(plan.updatedText.contains("\"adHocOffers\" : [\n\n          ],"))
    }

    @Test func missingGroupsAndInAppPurchasesAreCreated() throws {
        let text = "{\n  \"products\" : [],\n  \"subscriptionGroups\" : [],\n  \"version\" : {\n    \"major\" : 4,\n    \"minor\" : 0\n  }\n}\n"
        let configuration = try StoreKitConfiguration(text: text, path: "/tmp/Empty.storekit")
        let asc = catalog(.appStoreConnect, storefront: "USA", [
            CatalogProduct(productID: "coins", referenceName: "Coins", kind: .consumable, price: ProductPrice(amount: "1.990"), localizations: [ProductLocalization(locale: "en-US", name: "Coins", description: "100 coins")], familyShareable: false, sourceID: "11"),
            CatalogProduct(productID: "pass", referenceName: "Season Pass", kind: .nonRenewing, price: ProductPrice(amount: "9.99"), sourceID: "12"),
            CatalogProduct(productID: "plus", referenceName: "Plus", kind: .autoRenewable, groupName: "Plus", groupID: "31", groupLevel: 1, period: period("P1W"), price: ProductPrice(amount: "2.99"), sourceID: "13")
        ], groups: [SubscriptionGroupInfo(id: "31", referenceName: "Plus", localizations: [GroupLocalization(locale: "en-US", name: "Plus", customAppName: "Fernly")])])
        let plan = StoreKitFixer.plan(configuration: configuration, appStoreConnect: asc)
        #expect(plan.changes == [
            "coins: added as consumable",
            "pass: added as non-renewing subscription",
            "group Plus: added",
            "plus: added to group Plus",
            "group Plus: en-US localization added"
        ])
        let catalogAfter = try StoreKitConfiguration(text: plan.updatedText, path: "/tmp/Empty.storekit").catalog()
        #expect(catalogAfter.product("coins")?.price?.amount == "1.99")
        #expect(catalogAfter.product("coins")?.localizations == [ProductLocalization(locale: "en_US", name: "Coins", description: "100 coins")])
        #expect(catalogAfter.product("pass")?.kind == .nonRenewing)
        #expect(catalogAfter.product("plus")?.groupID == "31")
        #expect(catalogAfter.groups.first?.localizations == [GroupLocalization(locale: "en_US", name: "Plus", customAppName: "Fernly")])
    }

    @Test func productsInTheWrongSectionAreNotMoved() throws {
        let configuration = try fernlyStoreKit()
        let asc = catalog(.appStoreConnect, storefront: "USA", [CatalogProduct(productID: "com.example.fernly.lifetime", kind: .autoRenewable, period: period("P1M"))])
        let plan = StoreKitFixer.plan(configuration: configuration, appStoreConnect: asc)
        #expect(plan.changes.isEmpty)
        #expect(plan.skipped.first == "com.example.fernly.lifetime: auto-renewable subscription in App Store Connect, but in another section of the file; move it in Xcode")
    }
}

@Suite struct UnifiedDiffTests {
    @Test func identicalTextHasNoDiff() {
        #expect(UnifiedDiff.make(old: "a\nb\n", new: "a\nb\n", oldLabel: "a", newLabel: "b") == "")
    }

    @Test func singleChangeGetsContext() {
        let old = (1...10).map(String.init).joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "5\n", with: "five\n")
        #expect(UnifiedDiff.make(old: old, new: new, oldLabel: "a/f", newLabel: "b/f") == """
        --- a/f
        +++ b/f
        @@ -2,7 +2,7 @@
         2
         3
         4
        -5
        +five
         6
         7
         8

        """)
    }

    @Test func distantChangesGetSeparateHunks() {
        let old = (1...20).map(String.init).joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "\n2\n", with: "\ntwo\n").replacingOccurrences(of: "\n19\n", with: "\n19\nnineteen and a half\n")
        let diff = UnifiedDiff.make(old: old, new: new, oldLabel: "a", newLabel: "b")
        #expect(diff.components(separatedBy: "\n").filter { $0.hasPrefix("@@") } == ["@@ -1,5 +1,5 @@", "@@ -17,4 +17,5 @@"])
    }

    @Test func insertionIntoAnEmptyFile() {
        #expect(UnifiedDiff.make(old: "", new: "x\n", oldLabel: "a", newLabel: "b") == "--- a\n+++ b\n@@ -0,0 +1 @@\n+x\n")
    }

    func check(_ a: [String], _ b: [String]) -> Int {
        let operations = UnifiedDiff.script(a, b)
        var old: [String] = []
        var new: [String] = []
        var edits = 0
        for operation in operations {
            switch operation {
            case .equal(let i, let j):
                #expect(a[i] == b[j])
                old.append(a[i])
                new.append(b[j])
            case .delete(let i):
                old.append(a[i])
                edits += 1
            case .insert(let j):
                new.append(b[j])
                edits += 1
            }
        }
        #expect(old == a)
        #expect(new == b)
        return edits
    }

    @Test func scriptsAreMinimalAndRebuildBothTexts() {
        var state: UInt64 = 42
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 33) % bound
        }
        for _ in 0..<500 {
            let a = (0..<next(14)).map { _ in ["{", "}", "x"][next(3)] }
            let b = (0..<next(14)).map { _ in ["{", "}", "x"][next(3)] }
            var lengths = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
            #expect(check(a, b) == a.count + b.count - 2 * lengths[0][0], "\(a) \(b)")
        }
    }

    @Test func largeCatalogsAreDiffedInLinearSpace() {
        let block = ["        {", "          \"description\" : \"Pro\",", "          \"displayName\" : \"Pro\",", "          \"locale\" : \"en_US\"", "        }"]
        var old: [String] = []
        var new: [String] = []
        for product in 0..<5000 {
            old += ["      \"productID\" : \"com.example.\(product)\","] + block
            new += ["      \"productID\" : \"com.example.\(product)\","] + block
            if product % 10 == 0 {
                new += block.map { $0.replacingOccurrences(of: "en_US", with: "de_DE") }
            }
        }
        #expect(old.count == 30000)
        #expect(check(old, new) == 2500)
        let diff = UnifiedDiff.make(old: old.joined(separator: "\n") + "\n", new: new.joined(separator: "\n") + "\n", oldLabel: "a", newLabel: "b")
        #expect(diff.components(separatedBy: "\n").filter { $0.hasPrefix("+ ") }.count == 2500)
        #expect(!diff.contains("\n-"))
    }
}

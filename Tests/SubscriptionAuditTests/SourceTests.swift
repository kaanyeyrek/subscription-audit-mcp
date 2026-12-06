import CryptoKit
import Foundation
import Testing
@testable import SubscriptionAudit

@Suite struct CredentialsTests {
    @Test func tokenIsAnES256JWTThatVerifies() throws {
        let (credentials, publicKey) = try testCredentials()
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let token = try credentials.token(issuedAt: issuedAt)
        let parts = token.split(separator: ".").map(String.init)
        #expect(parts.count == 3)

        let header = try JSONDocument(data: try #require(base64URLDecode(parts[0]))).value
        #expect(header == .object(JSONObject(sorted: ["alg": .string("ES256"), "kid": .string(FakeIDs.keyID), "typ": .string("JWT")])))
        let payload = try JSONDocument(data: try #require(base64URLDecode(parts[1]))).value
        #expect(payload["aud"]?.stringValue == "appstoreconnect-v1")
        #expect(payload["iss"]?.stringValue == FakeIDs.issuer)
        #expect(payload["iat"]?.intValue == 1_800_000_000)
        #expect(payload["exp"]?.intValue == 1_800_000_000 + 19 * 60)

        let signature = try P256.Signing.ECDSASignature(rawRepresentation: try #require(base64URLDecode(parts[2])))
        #expect(signature.rawRepresentation.count == 64)
        #expect(publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
        #expect(!token.contains("="))
    }

    @Test func missingEnvironmentNamesEveryVariable() {
        #expect(throws: AuditError.missingEnvironment(["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"])) {
            try AppStoreConnectCredentials.fromEnvironment([:])
        }
        #expect(throws: AuditError.missingEnvironment(["ASC_ISSUER_ID"])) {
            try AppStoreConnectCredentials.fromEnvironment(["ASC_KEY_ID": FakeIDs.keyID, "ASC_KEY_PATH": "/nonexistent/AuthKey.p8"])
        }
        #expect(AuditError.missingEnvironment(["ASC_ISSUER_ID"]).description == "ASC_ISSUER_ID is not set. Set it in the environment of the process.")
    }

    @Test func keyFileProblemsDoNotPrintTheKey() throws {
        #expect(throws: AuditError.keyFile("cannot read the key file named by ASC_KEY_PATH")) {
            try AppStoreConnectCredentials.fromEnvironment(["ASC_KEY_ID": FakeIDs.keyID, "ASC_ISSUER_ID": FakeIDs.issuer, "ASC_KEY_PATH": "/nonexistent/AuthKey.p8"])
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).p8")
        try "-----BEGIN PRIVATE KEY-----\nnot a key\n-----END PRIVATE KEY-----\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: AuditError.keyFile("the private key is not a PEM encoded P-256 key; use the .p8 file App Store Connect gave you")) {
            try AppStoreConnectCredentials.fromEnvironment(["ASC_KEY_ID": FakeIDs.keyID, "ASC_ISSUER_ID": FakeIDs.issuer, "ASC_KEY_PATH": file.path])
        }
    }

    @Test func keyIsReadFromThePathInTheEnvironment() throws {
        let key = P256.Signing.PrivateKey()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).p8")
        try key.pemRepresentation.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let credentials = try AppStoreConnectCredentials.fromEnvironment(["ASC_KEY_ID": FakeIDs.keyID, "ASC_ISSUER_ID": FakeIDs.issuer, "ASC_KEY_PATH": file.path])
        let token = try credentials.token()
        let parts = token.split(separator: ".").map(String.init)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: try #require(base64URLDecode(parts[2])))
        #expect(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    private func base64URLDecode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64 += "="
        }
        return Data(base64Encoded: base64)
    }
}

@Suite struct AppStoreConnectSourceTests {
    @Test func loadsSubscriptionsAndInAppPurchases() async throws {
        let catalog = try await fernlyAppStoreConnect()
        #expect(catalog.label == "app \(FakeIDs.app)")
        #expect(catalog.storefront == "USA")
        #expect(catalog.products.map(\.productID) == [
            "com.example.fernly.lifetime",
            "com.example.fernly.pro.monthly",
            "com.example.fernly.pro.quarterly",
            "com.example.fernly.pro.yearly",
            "com.example.fernly.tip.small"
        ])

        let monthly = try #require(catalog.product("com.example.fernly.pro.monthly"))
        #expect(monthly.kind == .autoRenewable)
        #expect(monthly.referenceName == "Pro Monthly")
        #expect(monthly.period == period("P1M"))
        #expect(monthly.groupName == "Fernly Pro")
        #expect(monthly.groupID == "21000001")
        #expect(monthly.groupLevel == 2)
        #expect(monthly.introductoryOffer == nil)
        #expect(monthly.price == ProductPrice(amount: "4.99", currency: "USD", territory: "USA"))
        #expect(monthly.state == "APPROVED")
        #expect(monthly.familyShareable == true)
        #expect(monthly.localizations.map(\.locale) == ["en-US", "de-DE"])

        let yearly = try #require(catalog.product("com.example.fernly.pro.yearly"))
        #expect(yearly.introductoryOffer == IntroductoryOffer(mode: .freeTrial, period: period("P1W")))
        #expect(yearly.price?.amount == "39.99")

        let quarterly = try #require(catalog.product("com.example.fernly.pro.quarterly"))
        #expect(quarterly.price == nil)
        #expect(quarterly.state == "MISSING_METADATA")

        let lifetime = try #require(catalog.product("com.example.fernly.lifetime"))
        #expect(lifetime.kind == .nonConsumable)
        #expect(lifetime.price == ProductPrice(amount: "79.99", currency: "USD", territory: "USA"))

        let tip = try #require(catalog.product("com.example.fernly.tip.small"))
        #expect(tip.kind == .consumable)
        #expect(tip.price?.amount == "0.99")
        #expect(tip.state == "DEVELOPER_ACTION_NEEDED")

        #expect(catalog.groups == [SubscriptionGroupInfo(id: "21000001", referenceName: "Fernly Pro", localizations: [
            GroupLocalization(locale: "en-US", name: "Fernly Pro", state: "APPROVED"),
            GroupLocalization(locale: "de-DE", name: "Fernly Pro", state: "PREPARE_FOR_SUBMISSION")
        ])])
    }

    @Test func sendsSignedRequestsOnlyToAppStoreConnect() async throws {
        let recorder = RecordingTransport(try replayTransport())
        let (credentials, publicKey) = try testCredentials()
        _ = try await AppStoreConnectSource(transport: recorder, credentials: credentials).load(appID: FakeIDs.app, territory: "usa")
        let requests = recorder.requests
        #expect(requests.count == 21)
        #expect(requests.allSatisfy { $0.url.scheme == "https" && $0.url.host == "api.appstoreconnect.apple.com" })
        #expect(requests.contains { $0.url.query?.contains("cursor=Mg") == true })
        #expect(requests.contains { $0.url.path.hasSuffix("/automaticPrices") })
        let tokens = Set(requests.compactMap { $0.headers["Authorization"] })
        #expect(tokens.count == 1)
        let token = try #require(tokens.first?.replacingOccurrences(of: "Bearer ", with: ""))
        let parts = token.split(separator: ".").map(String.init)
        var signatureText = parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while signatureText.count % 4 != 0 {
            signatureText += "="
        }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: try #require(Data(base64Encoded: signatureText)))
        #expect(publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test func badArgumentsFailBeforeAnyRequest() async throws {
        let recorder = RecordingTransport(try replayTransport())
        let source = AppStoreConnectSource(transport: recorder, credentials: nil)
        await #expect(throws: AuditError.invalidArgument("the App Store Connect app id must be the numeric Apple ID, such as 1234567890")) {
            try await source.load(appID: "../apps", territory: "USA")
        }
        await #expect(throws: AuditError.invalidArgument("the territory must be a three-letter code, such as USA")) {
            try await source.load(appID: FakeIDs.app, territory: "US")
        }
        #expect(recorder.requests.isEmpty)
    }

    @Test func httpErrorsCarryAppleDetail() async throws {
        let body = #"{"errors":[{"status":"401","code":"NOT_AUTHORIZED","title":"Authentication credentials are missing or invalid.","detail":"Provide a properly configured and signed bearer token."}]}"#
        let source = AppStoreConnectSource(transport: StaticTransport(status: 401, body: body), credentials: nil)
        await #expect(throws: AuditError.http(source: .appStoreConnect, status: 401, path: "/v1/apps/\(FakeIDs.app)/subscriptionGroups", detail: "Provide a properly configured and signed bearer token.")) {
            try await source.load(appID: FakeIDs.app, territory: "USA")
        }
        let message = AuditError.http(source: .appStoreConnect, status: 401, path: "/v1/apps/1/subscriptionGroups", detail: "Bad token").description
        #expect(message == "App Store Connect returned HTTP 401 for GET /v1/apps/1/subscriptionGroups: Bad token. Check ASC_KEY_ID, ASC_ISSUER_ID and that the key has not been revoked.")
    }

    @Test(arguments: ["https://example.com/steal", "http://api.appstoreconnect.apple.com/v1/apps/1234567890/subscriptionGroups?cursor=Mg"])
    func nextLinksToOtherHostsOrPlainHTTPAreRefused(next: String) async throws {
        let body = #"{"data":[],"links":{"next":"\#(next)"}}"#
        let source = AppStoreConnectSource(transport: StaticTransport(status: 200, body: body), credentials: nil)
        await #expect(throws: AuditError.invalidResponse(source: .appStoreConnect, path: "/v1/apps/\(FakeIDs.app)/subscriptionGroups", reason: "the next page is not on https://api.appstoreconnect.apple.com")) {
            try await source.load(appID: FakeIDs.app, territory: "USA")
        }
    }

    @Test func offersWithAnImpossibleNumberOfPeriodsAreRefused() async throws {
        let body = #"{"data":[{"type":"subscriptions","id":"1","attributes":{"referenceName":"Pro","productId":"pro","subscriptionPeriod":"ONE_MONTH","offerMode":"FREE_TRIAL","duration":"ONE_WEEK","numberOfPeriods":9223372036854775807}}]}"#
        let source = AppStoreConnectSource(transport: StaticTransport(status: 200, body: body), credentials: nil)
        await #expect(throws: AuditError.invalidResponse(source: .appStoreConnect, path: "/v1/subscriptions/1/introductoryOffers", reason: "numberOfPeriods is 9223372036854775807; it must be 1 to 120")) {
            try await source.load(appID: FakeIDs.app, territory: "USA")
        }
    }

    @Test func concurrentLoadingKeepsTheOrder() async throws {
        let output = try await concurrentMap(Array(0..<9), limit: 3) { value in
            try await Task.sleep(for: .milliseconds((9 - value) * 3))
            return value * 10
        }
        #expect(output == [0, 10, 20, 30, 40, 50, 60, 70, 80])
        #expect(try await concurrentMap([Int](), limit: 4) { $0 } == [])
    }

    @Test func scheduledPricesAndExpiredOffersAreIgnored() {
        #expect(DateText.isActive(start: nil, end: nil, today: "2026-06-01", endInclusive: false))
        #expect(!DateText.isActive(start: "2099-01-01", end: nil, today: "2026-06-01", endInclusive: false))
        #expect(!DateText.isActive(start: "2024-01-01", end: "2025-01-01", today: "2026-06-01", endInclusive: false))
        #expect(DateText.isActive(start: nil, end: "2026-06-01", today: "2026-06-01", endInclusive: true))
        #expect(!DateText.isActive(start: nil, end: "2026-06-01", today: "2026-06-01", endInclusive: false))
        #expect(DateText.day(Date(timeIntervalSince1970: 0)) == "1970-01-01")
    }
}

@Suite struct RevenueCatSourceTests {
    @Test func loadsAppStoreProductsEntitlementsAndOfferings() async throws {
        let catalog = try await fernlyRevenueCat()
        #expect(catalog.label == "project \(FakeIDs.project)")
        #expect(catalog.products.map(\.productID) == [
            "com.example.fernly.lifetime",
            "com.example.fernly.pro.monthly",
            "com.example.fernly.pro.monthly.2023",
            "com.example.fernly.pro.quarterly",
            "com.example.fernly.pro.yearly"
        ])
        #expect(catalog.notes == ["1 product of other stores or apps left out"])
        #expect(catalog.archivedProductIDs == ["com.example.fernly.legacy"])
        let yearly = try #require(catalog.product("com.example.fernly.pro.yearly"))
        #expect(yearly.kind == .autoRenewable)
        #expect(yearly.period == period("P1Y"))
        #expect(yearly.introductoryOffer == IntroductoryOffer(mode: .freeTrial, period: period("P1W")))
        #expect(yearly.entitlements == ["pro"])
        #expect(catalog.product("com.example.fernly.pro.quarterly")?.entitlements == [])
        #expect(catalog.product("com.example.fernly.lifetime")?.kind == .nonConsumable)

        #expect(catalog.entitlements == [EntitlementInfo(id: "entl1a2b3c", lookupKey: "pro", displayName: "Pro", productIDs: [
            "com.example.fernly.lifetime", "com.example.fernly.pro.monthly", "com.example.fernly.pro.yearly"
        ])])
        #expect(catalog.offerings.map(\.lookupKey) == ["default", "winback"])
        let winback = try #require(catalog.offerings.last)
        #expect(winback.packages == [
            PackageInfo(id: "pkge2a", lookupKey: "$rc_monthly", appStoreProductIDs: ["com.example.fernly.pro.monthly.2023"]),
            PackageInfo(id: "pkge2b", lookupKey: "$rc_six_month", appStoreProductIDs: [], otherStoreProductCount: 1)
        ])
        #expect(catalog.offerings.first?.isCurrent == true)
    }

    @Test func sendsTheBearerKeyOnlyToRevenueCat() async throws {
        let recorder = RecordingTransport(try replayTransport())
        _ = try await RevenueCatSource(transport: recorder, apiKey: "sk_test_fake").load(projectID: FakeIDs.project)
        let requests = recorder.requests
        #expect(requests.count == 8)
        #expect(requests.allSatisfy { $0.url.scheme == "https" && $0.url.host == "api.revenuecat.com" })
        #expect(requests.allSatisfy { $0.headers["Authorization"] == "Bearer sk_test_fake" })
        #expect(requests.contains { $0.url.query?.contains("starting_after=prod1c") == true })
        #expect(!requests.contains { $0.url.path.contains("ofrng5e6f") })
    }

    @Test(arguments: ["https://example.com/v2/projects/proj1a2b3c4d/apps?starting_after=app1", "http://api.revenuecat.com/v2/projects/proj1a2b3c4d/apps?starting_after=app1"])
    func nextPagesOnOtherHostsOrPlainHTTPAreRefused(next: String) async throws {
        let body = #"{"items":[],"next_page":"\#(next)"}"#
        let source = RevenueCatSource(transport: StaticTransport(status: 200, body: body), apiKey: nil)
        await #expect(throws: AuditError.invalidResponse(source: .revenueCat, path: "/v2/projects/\(FakeIDs.project)/apps", reason: "the next page is not on https://api.revenuecat.com")) {
            try await source.load(projectID: FakeIDs.project)
        }
    }

    @Test func appFilterAndIDsAreChecked() async throws {
        let source = RevenueCatSource(transport: try replayTransport(), apiKey: nil)
        await #expect(throws: AuditError.invalidArgument("the RevenueCat project has no App Store or Mac App Store app with the id app5e6f7g8")) {
            try await source.load(projectID: FakeIDs.project, appID: "app5e6f7g8")
        }
        await #expect(throws: AuditError.invalidArgument("the RevenueCat project id may only contain letters, digits, '_' and '-'")) {
            try await source.load(projectID: "proj/../x")
        }
        #expect(throws: AuditError.missingEnvironment(["REVENUECAT_API_KEY"])) {
            try RevenueCatSource.apiKey(from: [:])
        }
    }

    @Test func macAppStoreAppsAreComparedOnlyWhenNamed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = "https://api.revenuecat.com/v2/projects/p"
        let files = [
            "apps.json": #"{"items":[{"id":"appios","type":"app_store"},{"id":"appmac","type":"mac_app_store"}],"next_page":null}"#,
            "products.json": #"{"items":[{"id":"prodi","store_identifier":"ios.pro","type":"non_consumable","state":"active","app_id":"appios"},{"id":"prodm","store_identifier":"mac.pro","type":"non_consumable","state":"active","app_id":"appmac"}],"next_page":null}"#,
            "empty.json": #"{"items":[],"next_page":null}"#,
            "index.json": #"{"\#(base)/apps?limit=100":"apps.json","\#(base)/products?limit=100":"products.json","\#(base)/entitlements?limit=100":"empty.json","\#(base)/offerings?limit=100":"empty.json"}"#
        ]
        for (name, text) in files {
            try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let source = RevenueCatSource(transport: try ReplayTransport(directory: directory), apiKey: nil)
        let byDefault = try await source.load(projectID: "p")
        #expect(byDefault.products.map(\.productID) == ["ios.pro"])
        #expect(byDefault.notes == ["1 product of other stores or apps left out"])
        let mac = try await source.load(projectID: "p", appID: "appmac")
        #expect(mac.products.map(\.productID) == ["mac.pro"])
    }

    @Test func oneTimeProductsMapByConsumableFlag() {
        let consumable = JSONValue.object(JSONObject(sorted: ["type": .string("one_time"), "one_time": .object(JSONObject(sorted: ["is_consumable": .bool(true)]))]))
        let permanent = JSONValue.object(JSONObject(sorted: ["type": .string("one_time"), "one_time": .object(JSONObject(sorted: ["is_consumable": .bool(false)]))]))
        #expect(RevenueCatSource.kind(consumable) == .consumable)
        #expect(RevenueCatSource.kind(permanent) == .nonConsumable)
        #expect(RevenueCatSource.kind(.object(JSONObject(sorted: ["type": .string("non_renewing_subscription")]))) == .nonRenewing)
        #expect(RevenueCatSource.kind(.object(JSONObject(sorted: ["type": .string("unknown")]))) == nil)
    }
}

@Suite struct ReplayTransportTests {
    @Test func unknownRequestsFailInsteadOfReachingTheNetwork() async throws {
        let transport = try replayTransport()
        let url = try #require(URL(string: "https://api.appstoreconnect.apple.com/v1/apps/999/subscriptionGroups?limit=200"))
        await #expect(throws: AuditError.replay("no saved response for GET \(url.absoluteString)")) {
            try await transport.get(APIRequest(url: url))
        }
    }

    @Test func entriesCanCarryAStatus() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try #"{"https://api.revenuecat.com/v2/projects/p/apps?limit=100": {"file": "error.json", "status": 403}}"#.write(to: directory.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        try #"{"message": "Key does not have access"}"#.write(to: directory.appendingPathComponent("error.json"), atomically: true, encoding: .utf8)
        let source = RevenueCatSource(transport: try ReplayTransport(directory: directory), apiKey: nil)
        await #expect(throws: AuditError.http(source: .revenueCat, status: 403, path: "/v2/projects/p/apps", detail: "Key does not have access")) {
            try await source.load(projectID: "p")
        }
    }

    @Test func aMissingIndexIsReported() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        #expect(throws: AuditError.replay("cannot read \(directory.appendingPathComponent("index.json").path)")) {
            try ReplayTransport(directory: directory)
        }
    }
}

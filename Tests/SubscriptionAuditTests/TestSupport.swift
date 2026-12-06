import CryptoKit
import Foundation
@testable import SubscriptionAudit

final class BundleMarker {}

enum Paths {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let examples = packageRoot.appendingPathComponent("Examples")
    static let replay = examples.appendingPathComponent("replay")
    static let storeKit = examples.appendingPathComponent("Fernly.storekit")
    static let fixtures = packageRoot.appendingPathComponent("Tests/SubscriptionAuditTests/Fixtures")

    static func executable(_ name: String) -> URL {
        let products = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
        return products.appendingPathComponent(name)
    }

    static func temporaryCopy(of source: URL, name: String? = nil) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("subscription-audit-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(name ?? source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
}

enum FakeIDs {
    static let app = "1234567890"
    static let project = "proj1a2b3c4d"
    static let keyID = "TESTKEY123"
    static let issuer = "00000000-0000-0000-0000-000000000000"
}

final class RecordingTransport: APITransport, @unchecked Sendable {
    private let base: any APITransport
    private let lock = NSLock()
    private var recorded: [APIRequest] = []

    init(_ base: any APITransport) {
        self.base = base
    }

    var requests: [APIRequest] {
        lock.withLock { recorded }
    }

    func get(_ request: APIRequest) async throws -> APIResponse {
        lock.withLock { recorded.append(request) }
        return try await base.get(request)
    }
}

struct StaticTransport: APITransport {
    var status: Int
    var body: String

    func get(_ request: APIRequest) async throws -> APIResponse {
        APIResponse(status: status, body: Data(body.utf8))
    }
}

func replayTransport() throws -> ReplayTransport {
    try ReplayTransport(directory: Paths.replay)
}

func fernlyAppStoreConnect(territory: String = "USA") async throws -> Catalog {
    try await AppStoreConnectSource(transport: replayTransport(), credentials: nil).load(appID: FakeIDs.app, territory: territory)
}

func fernlyRevenueCat() async throws -> Catalog {
    try await RevenueCatSource(transport: replayTransport(), apiKey: nil).load(projectID: FakeIDs.project)
}

func fernlyStoreKit() throws -> StoreKitConfiguration {
    try StoreKitConfiguration(path: Paths.storeKit.path)
}

func testCredentials() throws -> (AppStoreConnectCredentials, P256.Signing.PublicKey) {
    let key = P256.Signing.PrivateKey()
    let credentials = try AppStoreConnectCredentials(keyID: FakeIDs.keyID, issuerID: FakeIDs.issuer, privateKeyPEM: key.pemRepresentation)
    return (credentials, key.publicKey)
}

struct ProcessResult {
    var status: Int32
    var output: String
    var errors: String
}

func runProcess(_ executable: URL, _ arguments: [String], environment: [String: String] = [:], directory: URL = Paths.packageRoot) throws -> ProcessResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()].merging(environment) { $1 }
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let outputData = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return ProcessResult(
        status: process.terminationStatus,
        output: String(decoding: outputData, as: UTF8.self),
        errors: String(decoding: errorData, as: UTF8.self)
    )
}

func catalog(_ source: AuditSource, label: String = "test", storefront: String? = nil, _ products: [CatalogProduct], groups: [SubscriptionGroupInfo] = [], entitlements: [EntitlementInfo] = [], offerings: [OfferingInfo] = []) -> Catalog {
    Catalog(source: source, label: label, storefront: storefront, products: products, groups: groups, entitlements: entitlements, offerings: offerings)
}

func period(_ text: String) -> SubscriptionPeriod {
    SubscriptionPeriod(iso8601: text)!
}

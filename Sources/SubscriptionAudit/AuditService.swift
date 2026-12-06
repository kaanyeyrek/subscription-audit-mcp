import Foundation

public struct AuditInputs: Sendable, Hashable {
    public var appID: String?
    public var storeKitPath: String?
    public var revenueCatProjectID: String?
    public var revenueCatAppID: String?
    public var territory: String?
    public var locales: [String]

    public init(
        appID: String? = nil,
        storeKitPath: String? = nil,
        revenueCatProjectID: String? = nil,
        revenueCatAppID: String? = nil,
        territory: String? = nil,
        locales: [String] = []
    ) {
        self.appID = appID
        self.storeKitPath = storeKitPath
        self.revenueCatProjectID = revenueCatProjectID
        self.revenueCatAppID = revenueCatAppID
        self.territory = territory
        self.locales = locales
    }

    public var sourceCount: Int {
        [appID, storeKitPath, revenueCatProjectID].compactMap { $0 }.count
    }
}

public struct AuditService: Sendable {
    public static let replayEnvironmentKey = "SUBSCRIPTION_AUDIT_REPLAY"

    private let environment: [String: String]
    private let transport: any APITransport
    public let isReplaying: Bool
    private let today: Date

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, replayDirectory: String? = nil, today: Date = Date()) throws {
        self.environment = environment
        self.today = today
        let replay = replayDirectory ?? environment[Self.replayEnvironmentKey].flatMap { $0.isEmpty ? nil : $0 }
        if let replay {
            self.transport = try ReplayTransport(directory: URL(fileURLWithPath: NSString(string: replay).expandingTildeInPath))
            self.isReplaying = true
        } else {
            self.transport = URLSessionTransport()
            self.isReplaying = false
        }
    }

    public init(transport: any APITransport, environment: [String: String], today: Date = Date()) {
        self.environment = environment
        self.transport = transport
        self.isReplaying = false
        self.today = today
    }

    public func storeKit(_ path: String) throws -> StoreKitConfiguration {
        try StoreKitConfiguration(path: path)
    }

    public func appStoreConnect(appID: String, territory: String) async throws -> Catalog {
        let credentials = isReplaying ? nil : try AppStoreConnectCredentials.fromEnvironment(environment)
        return try await AppStoreConnectSource(transport: transport, credentials: credentials, today: today).load(appID: appID, territory: territory)
    }

    public func revenueCat(projectID: String, appID: String?) async throws -> Catalog {
        let key = isReplaying ? nil : try RevenueCatSource.apiKey(from: environment)
        return try await RevenueCatSource(transport: transport, apiKey: key).load(projectID: projectID, appID: appID)
    }

    public func territory(for inputs: AuditInputs, storeKit: StoreKitConfiguration?) throws -> String {
        if let territory = inputs.territory, !territory.isEmpty {
            let upper = territory.uppercased()
            guard upper.count == 3, upper.allSatisfy(\.isLetter) else {
                throw AuditError.invalidArgument("the territory must be a three-letter code, such as USA")
            }
            return upper
        }
        return storeKit?.effectiveStorefront ?? StoreKitConfiguration.defaultStorefront
    }

    public func audit(_ inputs: AuditInputs, minimumSeverity: Severity = .info) async throws -> AuditReport {
        guard inputs.sourceCount > 0 else {
            throw AuditError.invalidArgument("give at least one source: an App Store Connect app id, a .storekit file or a RevenueCat project id")
        }
        let storeKit = try inputs.storeKitPath.map(self.storeKit)
        let territory = try territory(for: inputs, storeKit: storeKit)
        var catalogs: [Catalog] = []
        if let storeKit {
            catalogs.append(storeKit.catalog())
        }
        if let appID = inputs.appID {
            catalogs.append(try await appStoreConnect(appID: appID, territory: territory))
        }
        if let project = inputs.revenueCatProjectID {
            catalogs.append(try await revenueCat(projectID: project, appID: inputs.revenueCatAppID))
        }
        return Auditor.audit(catalogs, territory: territory, locales: inputs.locales, minimumSeverity: minimumSeverity)
    }

    public func products(source: AuditSource, inputs: AuditInputs) async throws -> Catalog {
        switch source {
        case .appStoreConnect:
            guard let appID = inputs.appID else {
                throw AuditError.invalidArgument("app_id is required for the App Store Connect source")
            }
            let storeKit = try inputs.storeKitPath.map(self.storeKit)
            return try await appStoreConnect(appID: appID, territory: try territory(for: inputs, storeKit: storeKit))
        case .storeKit:
            guard let path = inputs.storeKitPath else {
                throw AuditError.invalidArgument("storekit_path is required for the StoreKit source")
            }
            return try storeKit(path).catalog()
        case .revenueCat:
            guard let project = inputs.revenueCatProjectID else {
                throw AuditError.invalidArgument("revenuecat_project_id is required for the RevenueCat source")
            }
            return try await revenueCat(projectID: project, appID: inputs.revenueCatAppID)
        }
    }

    public func previewStoreKitFix(storeKitPath: String, appID: String, territory: String? = nil) async throws -> StoreKitFixPlan {
        let configuration = try storeKit(storeKitPath)
        let inputs = AuditInputs(appID: appID, storeKitPath: storeKitPath, territory: territory)
        let catalog = try await appStoreConnect(appID: appID, territory: try self.territory(for: inputs, storeKit: configuration))
        return StoreKitFixer.plan(configuration: configuration, appStoreConnect: catalog)
    }

    public static func locales(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

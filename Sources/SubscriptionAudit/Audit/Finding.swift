import Foundation

public enum Severity: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case info
    case warning
    case error

    private var rank: Int {
        switch self {
        case .info: 0
        case .warning: 1
        case .error: 2
        }
    }

    public static func < (lhs: Severity, rhs: Severity) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum FindingCode: String, Sendable, Hashable, Codable, CaseIterable {
    case missingInAppStoreConnect = "missing_in_app_store_connect"
    case missingInStoreKit = "missing_in_storekit"
    case missingInRevenueCat = "missing_in_revenuecat"
    case productWithoutEntitlement = "product_without_entitlement"
    case packageMissingProduct = "package_missing_product"
    case typeMismatch = "type_mismatch"
    case durationMismatch = "duration_mismatch"
    case introOfferMismatch = "intro_offer_mismatch"
    case trialLengthMismatch = "trial_length_mismatch"
    case priceMismatch = "price_mismatch"
    case storefrontMismatch = "storefront_mismatch"
    case missingLocalization = "missing_localization"
    case blockedState = "blocked_state"
    case duplicateReferenceName = "duplicate_reference_name"
}

public struct SourceValue: Sendable, Hashable, Codable {
    public var source: AuditSource
    public var value: String

    public init(_ source: AuditSource, _ value: String) {
        self.source = source
        self.value = value
    }
}

public struct Finding: Sendable, Hashable, Codable {
    public var id: String
    public var code: FindingCode
    public var severity: Severity
    public var subject: String
    public var message: String
    public var values: [SourceValue]
    public var suggestion: String

    public init(
        code: FindingCode,
        severity: Severity,
        subject: String,
        message: String,
        values: [SourceValue],
        suggestion: String
    ) {
        self.id = "\(code.rawValue):\(subject)"
        self.code = code
        self.severity = severity
        self.subject = subject
        self.message = message
        self.values = values
        self.suggestion = suggestion
    }
}

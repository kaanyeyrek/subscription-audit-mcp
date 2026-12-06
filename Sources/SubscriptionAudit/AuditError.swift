import Foundation

public enum AuditError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case missingEnvironment([String])
    case keyFile(String)
    case invalidArgument(String)
    case http(source: AuditSource, status: Int, path: String, detail: String?)
    case network(source: AuditSource, path: String, reason: String)
    case invalidResponse(source: AuditSource, path: String, reason: String)
    case storeKitFile(path: String, reason: String)
    case replay(String)
    case fix(String)

    public var description: String {
        switch self {
        case .missingEnvironment(let names):
            let list = Auditor.list(names)
            return "\(list) \(names.count == 1 ? "is" : "are") not set. Set \(names.count == 1 ? "it" : "them") in the environment of the process."
        case .keyFile(let reason):
            return reason
        case .invalidArgument(let reason):
            return reason
        case .http(let source, let status, let path, let detail):
            var text = "\(source.displayName) returned HTTP \(status) for GET \(path)"
            if let detail, !detail.isEmpty {
                text += ": \(detail)"
            }
            switch status {
            case 401:
                text += source == .appStoreConnect
                    ? ". Check ASC_KEY_ID, ASC_ISSUER_ID and that the key has not been revoked."
                    : ". Check REVENUECAT_API_KEY; the v2 API needs a secret key created for API v2."
            case 403:
                text += ". The key does not have access to this resource."
            case 404:
                text += ". Check the ID."
            case 429:
                text += ". The rate limit was reached; try again in a minute."
            default:
                break
            }
            return text
        case .network(let source, let path, let reason):
            return "GET \(path) to \(source.displayName) failed: \(reason)"
        case .invalidResponse(let source, let path, let reason):
            return "\(source.displayName) sent an unexpected response for GET \(path): \(reason)"
        case .storeKitFile(let path, let reason):
            return "\(path): \(reason)"
        case .replay(let reason):
            return "replay: \(reason)"
        case .fix(let reason):
            return reason
        }
    }

    public var errorDescription: String? {
        description
    }
}

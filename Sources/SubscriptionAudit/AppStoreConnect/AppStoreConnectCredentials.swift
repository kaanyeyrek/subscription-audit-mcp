import CryptoKit
import Foundation

public struct AppStoreConnectCredentials: Sendable {
    public let keyID: String
    public let issuerID: String
    private let keyData: Data

    public init(keyID: String, issuerID: String, privateKeyPEM: String) throws {
        let key: P256.Signing.PrivateKey
        do {
            key = try P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)
        } catch {
            throw AuditError.keyFile("the private key is not a PEM encoded P-256 key; use the .p8 file App Store Connect gave you")
        }
        self.keyID = keyID
        self.issuerID = issuerID
        self.keyData = key.rawRepresentation
    }

    public static func fromEnvironment(_ environment: [String: String]) throws -> AppStoreConnectCredentials {
        let names = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"]
        let missing = names.filter { (environment[$0] ?? "").isEmpty }
        if !missing.isEmpty {
            throw AuditError.missingEnvironment(missing)
        }
        let path = NSString(string: environment["ASC_KEY_PATH"]!).expandingTildeInPath
        guard let pem = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw AuditError.keyFile("cannot read the key file named by ASC_KEY_PATH")
        }
        return try AppStoreConnectCredentials(keyID: environment["ASC_KEY_ID"]!, issuerID: environment["ASC_ISSUER_ID"]!, privateKeyPEM: pem)
    }

    public func token(issuedAt date: Date = Date(), lifetime: TimeInterval = 19 * 60) throws -> String {
        let issuedAt = Int(date.timeIntervalSince1970)
        let header = JSONObject(sorted: [
            "alg": .string("ES256"),
            "kid": .string(keyID),
            "typ": .string("JWT")
        ])
        let payload = JSONObject(sorted: [
            "aud": .string("appstoreconnect-v1"),
            "exp": .integer(issuedAt + Int(lifetime)),
            "iat": .integer(issuedAt),
            "iss": .string(issuerID)
        ])
        let signingInput = Self.base64URL(compactJSON(.object(header))) + "." + Self.base64URL(compactJSON(.object(payload)))
        let key = try P256.Signing.PrivateKey(rawRepresentation: keyData)
        let signature = try key.signature(for: Data(signingInput.utf8))
        return signingInput + "." + Self.base64URL(signature.rawRepresentation)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func compactJSON(_ value: JSONValue) -> Data {
        let format = JSONFormat(expandedEmptyContainers: false, escapesSlashes: false, trailingNewline: false)
        return Data(JSONWriter(format: format).writeCompact(value).utf8)
    }
}

actor AppStoreConnectTokenProvider {
    private let credentials: AppStoreConnectCredentials
    private var cached: (token: String, created: Date)?

    init(credentials: AppStoreConnectCredentials) {
        self.credentials = credentials
    }

    func token() throws -> String {
        let now = Date()
        if let cached, now.timeIntervalSince(cached.created) < 15 * 60 {
            return cached.token
        }
        let token = try credentials.token(issuedAt: now)
        cached = (token, now)
        return token
    }
}

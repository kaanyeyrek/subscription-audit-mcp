import Foundation

struct ResourceIdentifier: Sendable, Hashable {
    var type: String
    var id: String
}

struct JSONAPIResource: Sendable {
    var type: String
    var id: String
    var attributes: JSONObject
    var relationships: [String: [ResourceIdentifier]]

    var identifier: ResourceIdentifier {
        ResourceIdentifier(type: type, id: id)
    }

    func string(_ key: String) -> String? {
        attributes[key]?.stringValue
    }

    func relationship(_ key: String) -> ResourceIdentifier? {
        relationships[key]?.first
    }

    init(json: JSONValue) throws {
        guard let type = json["type"]?.stringValue, let id = json["id"]?.stringValue else {
            throw AuditError.invalidResponse(source: .appStoreConnect, path: "", reason: "a resource has no type or id")
        }
        self.type = type
        self.id = id
        self.attributes = json["attributes"]?.objectValue ?? JSONObject()
        var relationships: [String: [ResourceIdentifier]] = [:]
        for entry in json["relationships"]?.objectValue?.entries ?? [] {
            switch entry.value["data"] {
            case .object(let object)?:
                if let type = object["type"]?.stringValue, let id = object["id"]?.stringValue {
                    relationships[entry.key] = [ResourceIdentifier(type: type, id: id)]
                }
            case .array(let items)?:
                relationships[entry.key] = items.compactMap { item in
                    guard let type = item["type"]?.stringValue, let id = item["id"]?.stringValue else { return nil }
                    return ResourceIdentifier(type: type, id: id)
                }
            default:
                break
            }
        }
        self.relationships = relationships
    }
}

struct JSONAPICollection: Sendable {
    var data: [JSONAPIResource] = []
    var included: [ResourceIdentifier: JSONAPIResource] = [:]

    func resolve(_ identifier: ResourceIdentifier?) -> JSONAPIResource? {
        identifier.flatMap { included[$0] }
    }
}

struct JSONAPISingle: Sendable {
    var data: JSONAPIResource?
}

struct AppStoreConnectClient: Sendable {
    static let base = "https://api.appstoreconnect.apple.com"

    let transport: any APITransport
    let tokenProvider: AppStoreConnectTokenProvider?

    func collection(_ path: String, query: [(String, String)] = []) async throws -> JSONAPICollection {
        var result = JSONAPICollection()
        var next: URL? = try url(path, query: query)
        var pages = 0
        while let current = next {
            pages += 1
            if pages > 50 {
                throw AuditError.invalidResponse(source: .appStoreConnect, path: path, reason: "more than 50 pages")
            }
            let document = try await fetch(current, path: path)
            guard case .array(let items)? = document["data"] else {
                throw AuditError.invalidResponse(source: .appStoreConnect, path: path, reason: "data is not a list")
            }
            for item in items {
                result.data.append(try JSONAPIResource(json: item))
            }
            for item in document["included"]?.arrayValue ?? [] {
                let resource = try JSONAPIResource(json: item)
                result.included[resource.identifier] = resource
            }
            next = document["links"]?["next"]?.stringValue.flatMap(URL.init(string:))
            if let next, next.scheme != "https" || next.host != "api.appstoreconnect.apple.com" {
                throw AuditError.invalidResponse(source: .appStoreConnect, path: path, reason: "the next page is not on https://api.appstoreconnect.apple.com")
            }
        }
        return result
    }

    func single(_ path: String, query: [(String, String)] = []) async throws -> JSONAPISingle {
        let document = try await fetch(try url(path, query: query), path: path)
        switch document["data"] {
        case .object?:
            return JSONAPISingle(data: try JSONAPIResource(json: document["data"]!))
        default:
            return JSONAPISingle(data: nil)
        }
    }

    private func fetch(_ url: URL, path: String) async throws -> JSONValue {
        var headers = ["Accept": "application/json"]
        if let tokenProvider {
            headers["Authorization"] = "Bearer \(try await tokenProvider.token())"
        }
        let response: APIResponse
        do {
            response = try await transport.get(APIRequest(url: url, headers: headers))
        } catch let error as AuditError {
            throw error
        } catch {
            throw AuditError.network(source: .appStoreConnect, path: path, reason: error.localizedDescription)
        }
        guard (200..<300).contains(response.status) else {
            throw AuditError.http(source: .appStoreConnect, status: response.status, path: path, detail: Self.errorDetail(response.body))
        }
        do {
            return try JSONDocument(data: response.body).value
        } catch {
            throw AuditError.invalidResponse(source: .appStoreConnect, path: path, reason: "the body is not JSON")
        }
    }

    static func errorDetail(_ body: Data) -> String? {
        guard let document = try? JSONDocument(data: body).value,
              let first = document["errors"]?.arrayValue?.first else {
            return nil
        }
        return first["detail"]?.stringValue ?? first["title"]?.stringValue
    }

    private func url(_ path: String, query: [(String, String)]) throws -> URL {
        var text = Self.base + path
        if !query.isEmpty {
            text += "?" + query.map { "\(QueryEncoding.encode($0.0))=\(QueryEncoding.encode($0.1))" }.joined(separator: "&")
        }
        guard let url = URL(string: text) else {
            throw AuditError.invalidArgument("cannot build a URL for \(path)")
        }
        return url
    }
}

enum QueryEncoding {
    private static let allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~,")
        return set
    }()

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func encodePathSegment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

func concurrentMap<Item: Sendable, Output: Sendable>(
    _ items: [Item],
    limit: Int,
    _ transform: @escaping @Sendable (Item) async throws -> Output
) async throws -> [Output] {
    var results = [Output?](repeating: nil, count: items.count)
    try await withThrowingTaskGroup(of: (Int, Output).self) { group in
        var nextIndex = 0
        while nextIndex < min(limit, items.count) {
            let index = nextIndex
            let item = items[index]
            group.addTask { (index, try await transform(item)) }
            nextIndex += 1
        }
        while let (index, output) = try await group.next() {
            results[index] = output
            if nextIndex < items.count {
                let next = nextIndex
                let item = items[next]
                group.addTask { (next, try await transform(item)) }
                nextIndex += 1
            }
        }
    }
    return results.map { $0! }
}

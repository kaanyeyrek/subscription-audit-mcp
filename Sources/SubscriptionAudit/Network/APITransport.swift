import Foundation

public struct APIRequest: Sendable, Hashable {
    public let url: URL
    public let headers: [String: String]

    public init(url: URL, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }
}

public struct APIResponse: Sendable, Hashable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

public protocol APITransport: Sendable {
    func get(_ request: APIRequest) async throws -> APIResponse
}

public struct URLSessionTransport: APITransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 30) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpAdditionalHeaders = ["User-Agent": "subscription-audit/\(SubscriptionAuditVersion.current)"]
        self.session = URLSession(configuration: configuration)
    }

    public func get(_ request: APIRequest) async throws -> APIResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "GET"
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return APIResponse(status: status, body: data)
    }
}

public struct ReplayTransport: APITransport {
    public let directory: URL
    private let index: [String: Entry]

    struct Entry: Sendable {
        var file: String
        var status: Int
    }

    public init(directory: URL) throws {
        self.directory = directory
        let indexURL = directory.appendingPathComponent("index.json")
        let data: Data
        do {
            data = try Data(contentsOf: indexURL)
        } catch {
            throw AuditError.replay("cannot read \(indexURL.path)")
        }
        guard case .object(let object) = try JSONDocument(data: data).value else {
            throw AuditError.replay("\(indexURL.path) must be a JSON object that maps URLs to files")
        }
        var index: [String: Entry] = [:]
        for entry in object.entries {
            switch entry.value {
            case .string(let file):
                index[entry.key] = Entry(file: file, status: 200)
            case .object(let details):
                guard let file = details["file"]?.stringValue else {
                    throw AuditError.replay("the entry for \(entry.key) has no file")
                }
                index[entry.key] = Entry(file: file, status: details["status"]?.intValue ?? 200)
            default:
                throw AuditError.replay("the entry for \(entry.key) must be a file name or an object")
            }
        }
        self.index = index
    }

    public func get(_ request: APIRequest) async throws -> APIResponse {
        guard let entry = index[request.url.absoluteString] else {
            throw AuditError.replay("no saved response for GET \(request.url.absoluteString)")
        }
        let fileURL = directory.appendingPathComponent(entry.file)
        guard let body = try? Data(contentsOf: fileURL) else {
            throw AuditError.replay("cannot read \(fileURL.path)")
        }
        return APIResponse(status: entry.status, body: body)
    }
}

public enum SubscriptionAuditVersion {
    public static let current = "0.1.0"
}

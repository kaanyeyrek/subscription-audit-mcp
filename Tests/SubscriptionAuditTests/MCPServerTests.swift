import Foundation
import Testing
@testable import SubscriptionAudit

final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []
    private let available = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.append(data)
        }
    }

    private func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var complete: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            complete.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lines += complete
        lock.unlock()
        for _ in complete {
            available.signal()
        }
    }

    func next(timeout: TimeInterval = 20) -> String? {
        guard available.wait(timeout: .now() + timeout) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return lines.removeFirst()
    }
}

final class MCPServerProcess {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let reader: LineReader
    private var nextID = 1

    init(executable: URL = Paths.executable("subscription-audit-mcp"), arguments: [String] = [], environment: [String: String] = ["SUBSCRIPTION_AUDIT_REPLAY": Paths.replay.path]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()].merging(environment) { $1 }
        process.currentDirectoryURL = Paths.packageRoot
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        reader = LineReader(output.fileHandleForReading)
        try process.run()
    }

    deinit {
        if process.isRunning {
            process.terminate()
        }
    }

    func send(_ line: String) {
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    func send(_ message: JSONValue) {
        send(JSONWriter(format: .xcode).writeCompact(message))
    }

    func receive() throws -> JSONValue {
        guard let line = reader.next() else {
            throw AuditError.replay("no message from the server within the time limit")
        }
        return try JSONDocument(text: line).value
    }

    @discardableResult
    func request(_ method: String, _ params: JSONValue? = nil) throws -> JSONValue {
        let id = nextID
        nextID += 1
        var message = JSONObject(sorted: ["jsonrpc": .string("2.0"), "id": .integer(id), "method": .string(method)])
        if let params {
            message["params"] = params
        }
        send(.object(message))
        let response = try receive()
        #expect(response["id"]?.intValue == id)
        #expect(response["jsonrpc"]?.stringValue == "2.0")
        return response
    }

    func notify(_ method: String) {
        send(.object(JSONObject(sorted: ["jsonrpc": .string("2.0"), "method": .string(method)])))
    }

    func initialize(protocolVersion: String = "2025-06-18") throws -> JSONValue {
        let response = try request("initialize", .object(JSONObject(sorted: [
            "protocolVersion": .string(protocolVersion),
            "capabilities": .object(JSONObject()),
            "clientInfo": .object(JSONObject(sorted: ["name": .string("subscription-audit-tests"), "version": .string("1.0")]))
        ])))
        notify("notifications/initialized")
        return response
    }

    func callTool(_ name: String, _ arguments: [String: JSONValue]) throws -> JSONValue {
        try request("tools/call", .object(JSONObject(sorted: ["name": .string(name), "arguments": .object(JSONObject(sorted: arguments))])))
    }

    func close() -> Int32 {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

extension JSONValue {
    var toolText: String {
        self["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
    }

    var isToolError: Bool {
        self["result"]?["isError"]?.boolValue == true
    }
}

@Suite(.serialized) struct MCPServerTests {
    let storeKit = Paths.storeKit.path

    @Test func sessionInitializesListsToolsAndCallsEachReadOnlyTool() throws {
        let server = try MCPServerProcess()
        let initialized = try server.initialize()
        let result = try #require(initialized["result"])
        #expect(result["protocolVersion"]?.stringValue == "2025-06-18")
        #expect(result["serverInfo"]?["name"]?.stringValue == "subscription-audit-mcp")
        #expect(result["serverInfo"]?["version"]?.stringValue == SubscriptionAuditVersion.current)
        #expect(result["capabilities"]?["tools"] != nil)
        #expect(result["instructions"]?.stringValue?.contains("apply_storekit_fix") == true)

        let list = try server.request("tools/list")
        let tools = try #require(list["result"]?["tools"]?.arrayValue)
        #expect(tools.compactMap { $0["name"]?.stringValue } == ["audit", "list_products", "explain_finding", "preview_storekit_fix", "apply_storekit_fix"])
        for tool in tools {
            #expect(tool["inputSchema"]?["type"]?.stringValue == "object")
            #expect(tool["inputSchema"]?["additionalProperties"]?.boolValue == false)
            #expect((tool["description"]?.stringValue?.count ?? 0) > 80)
            let readOnly = tool["annotations"]?["readOnlyHint"]?.boolValue
            #expect(readOnly == (tool["name"]?.stringValue != "apply_storekit_fix"))
        }
        let apply = try #require(tools.last)
        #expect(apply["annotations"]?["destructiveHint"]?.boolValue == true)
        #expect(apply["inputSchema"]?["required"] == .array([.string("token")]))

        let audit = try server.callTool("audit", [
            "app_id": .string(FakeIDs.app),
            "storekit_path": .string(storeKit),
            "revenuecat_project_id": .string(FakeIDs.project),
            "locales": .array([.string("en-US"), .string("de-DE"), .string("tr")])
        ])
        #expect(!audit.isToolError)
        #expect(audit.toolText.hasSuffix("7 errors, 13 warnings, 0 info"))
        let structured = try #require(audit["result"]?["structuredContent"])
        #expect(structured["errors"]?.intValue == 7)
        #expect(structured["findings"]?.arrayValue?.count == 20)
        #expect(structured["findings"]?.arrayValue?.first?["values"]?.arrayValue?.count == 3)

        let errorsOnly = try server.callTool("audit", [
            "app_id": .string(FakeIDs.app), "storekit_path": .string(storeKit), "min_severity": .string("error")
        ])
        #expect(errorsOnly["result"]?["structuredContent"]?["warnings"]?.intValue == 0)

        let products = [
            ("app_store_connect", ["app_id": JSONValue.string(FakeIDs.app)], "App Store Connect: app 1234567890, 5 products"),
            ("storekit", ["storekit_path": .string(storeKit)], ".storekit: Fernly.storekit, 5 products"),
            ("revenuecat", ["revenuecat_project_id": .string(FakeIDs.project)], "RevenueCat: project proj1a2b3c4d, 5 products")
        ]
        for (source, arguments, heading) in products {
            let response = try server.callTool("list_products", arguments.merging(["source": .string(source)]) { $1 })
            #expect(!response.isToolError)
            #expect(response.toolText.hasPrefix(heading))
            #expect(response["result"]?["structuredContent"]?["source"]?.stringValue == source)
        }

        let explanation = try server.callTool("explain_finding", ["code": .string("trial_length_mismatch")])
        #expect(explanation.toolText.hasPrefix("trial_length_mismatch: The free trial length differs between sources"))
        #expect(explanation["result"]?["structuredContent"]?["howToFix"]?.arrayValue?.isEmpty == false)

        let preview = try server.callTool("preview_storekit_fix", ["storekit_path": .string(storeKit), "app_id": .string(FakeIDs.app)])
        #expect(!preview.isToolError)
        #expect(preview.toolText.hasPrefix("--- a/Fernly.storekit\n+++ b/Fernly.storekit\n"))
        #expect(preview.toolText.contains("Nothing was written."))
        #expect(preview["result"]?["structuredContent"]?["token"]?.stringValue?.count == 20)
        #expect(try String(contentsOf: Paths.storeKit, encoding: .utf8) == fernlyStoreKit().text)

        #expect(server.close() == 0)
    }

    @Test func previewThenApplyWritesOnlyWithTheToken() throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let original = try String(contentsOf: copy, encoding: .utf8)
        let server = try MCPServerProcess()
        _ = try server.initialize()

        let wrong = try server.callTool("apply_storekit_fix", ["token": .string("0000")])
        #expect(wrong.isToolError)
        #expect(wrong.toolText == "unknown or expired token. Run preview_storekit_fix again and use the token it returns.")
        #expect(try String(contentsOf: copy, encoding: .utf8) == original)

        let preview = try server.callTool("preview_storekit_fix", ["storekit_path": .string(copy.path), "app_id": .string(FakeIDs.app)])
        let token = try #require(preview["result"]?["structuredContent"]?["token"]?.stringValue)
        #expect(try String(contentsOf: copy, encoding: .utf8) == original)

        let applied = try server.callTool("apply_storekit_fix", ["token": .string(token)])
        #expect(!applied.isToolError)
        #expect(applied.toolText == "Wrote 14 changes to \(copy.path).")
        let written = try String(contentsOf: copy, encoding: .utf8)
        #expect(written != original)
        #expect(written.contains("\"recurringSubscriptionPeriod\" : \"P1Y\""))

        let reused = try server.callTool("apply_storekit_fix", ["token": .string(token)])
        #expect(reused.isToolError)

        let again = try server.callTool("preview_storekit_fix", ["storekit_path": .string(copy.path), "app_id": .string(FakeIDs.app)])
        #expect(again.toolText.hasPrefix("Fernly.storekit already matches App Store Connect."))
        #expect(again["result"]?["structuredContent"]?["token"] == nil)
        #expect(server.close() == 0)
    }

    @Test func sameNamedFilesInOtherFoldersGetTheirOwnTokens() throws {
        let first = try Paths.temporaryCopy(of: Paths.storeKit, name: "Same.storekit")
        let second = try Paths.temporaryCopy(of: Paths.storeKit, name: "Same.storekit")
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        let original = try String(contentsOf: first, encoding: .utf8)
        let server = try MCPServerProcess()
        _ = try server.initialize()
        let firstPreview = try server.callTool("preview_storekit_fix", ["storekit_path": .string(first.path), "app_id": .string(FakeIDs.app)])
        let secondPreview = try server.callTool("preview_storekit_fix", ["storekit_path": .string(second.path), "app_id": .string(FakeIDs.app)])
        let firstToken = try #require(firstPreview["result"]?["structuredContent"]?["token"]?.stringValue)
        let secondToken = try #require(secondPreview["result"]?["structuredContent"]?["token"]?.stringValue)
        #expect(firstToken != secondToken)

        let applied = try server.callTool("apply_storekit_fix", ["token": .string(firstToken)])
        #expect(applied.toolText == "Wrote 14 changes to \(first.path).")
        #expect(try String(contentsOf: first, encoding: .utf8) != original)
        #expect(try String(contentsOf: second, encoding: .utf8) == original)

        let appliedSecond = try server.callTool("apply_storekit_fix", ["token": .string(secondToken)])
        #expect(appliedSecond.toolText == "Wrote 14 changes to \(second.path).")
        #expect(try String(contentsOf: second, encoding: .utf8) == String(contentsOf: first, encoding: .utf8))
        #expect(server.close() == 0)
    }

    @Test func applyRefusesAFileThatChangedAfterThePreview() throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let server = try MCPServerProcess()
        _ = try server.initialize()
        let preview = try server.callTool("preview_storekit_fix", ["storekit_path": .string(copy.path), "app_id": .string(FakeIDs.app)])
        let token = try #require(preview["result"]?["structuredContent"]?["token"]?.stringValue)
        let edited = try String(contentsOf: copy, encoding: .utf8).replacingOccurrences(of: "\"1.99\"", with: "\"2.99\"")
        try edited.write(to: copy, atomically: true, encoding: .utf8)
        let applied = try server.callTool("apply_storekit_fix", ["token": .string(token)])
        #expect(applied.isToolError)
        #expect(applied.toolText == "\(copy.path) changed after the preview. Run the preview again and review the new diff.")
        #expect(try String(contentsOf: copy, encoding: .utf8) == edited)
        #expect(server.close() == 0)
    }

    @Test func aCorruptStoreKitFileIsAToolErrorAndTheServerKeepsRunning() throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit, name: "Corrupt.storekit")
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let text = try String(contentsOf: copy, encoding: .utf8)
            .replacingOccurrences(of: "\"internalID\" : \"C4A81F02\",", with: "\"internalID\" : \"C4A81F02\",\n            \"numberOfPeriods\" : 9223372036854775807,")
            .replacingOccurrences(of: "\"subscriptionPeriod\" : \"P2W\"", with: "\"subscriptionPeriod\" : \"P2M\"")
        try text.write(to: copy, atomically: true, encoding: .utf8)
        let server = try MCPServerProcess()
        _ = try server.initialize()
        for (tool, arguments) in [
            ("list_products", ["source": JSONValue.string("storekit"), "storekit_path": .string(copy.path)]),
            ("audit", ["storekit_path": .string(copy.path), "app_id": .string(FakeIDs.app)]),
            ("preview_storekit_fix", ["storekit_path": .string(copy.path), "app_id": .string(FakeIDs.app)])
        ] {
            let response = try server.callTool(tool, arguments)
            #expect(response.isToolError, "\(tool)")
            #expect(response.toolText == "\(copy.path): com.example.fernly.pro.yearly: the introductory offer's numberOfPeriods is 9223372036854775807; it must be 1 to 120")
        }
        let ping = try server.request("ping")
        #expect(ping["result"] == .object(JSONObject()))
        #expect(server.close() == 0)
    }

    @Test func protocolVersionIsNegotiated() throws {
        for (requested, expected) in [("2025-11-25", "2025-11-25"), ("2024-11-05", "2024-11-05"), ("1999-01-01", "2025-11-25")] {
            let server = try MCPServerProcess()
            let response = try server.initialize(protocolVersion: requested)
            #expect(response["result"]?["protocolVersion"]?.stringValue == expected)
            #expect(server.close() == 0)
        }
    }

    @Test func protocolErrorsUseJSONRPCCodes() throws {
        let server = try MCPServerProcess()
        let early = try server.request("ping")
        #expect(early["result"] == .object(JSONObject()))

        _ = try server.initialize()
        let unknownMethod = try server.request("resources/list")
        #expect(unknownMethod["error"]?["code"]?.intValue == -32601)

        let unknownTool = try server.callTool("delete_everything", [:])
        #expect(unknownTool["error"]?["code"]?.intValue == -32602)
        #expect(unknownTool["error"]?["message"]?.stringValue?.contains("Unknown tool: delete_everything") == true)

        let again = try server.initialize()
        #expect(again["error"]?["code"]?.intValue == -32600)

        server.send("{\"jsonrpc\": \"2.0\", \"id\": 99, \"method\": ")
        let parse = try server.receive()
        #expect(parse["error"]?["code"]?.intValue == -32700)

        let ping = try server.request("ping")
        #expect(ping["result"] == .object(JSONObject()))
        #expect(server.close() == 0)
    }

    @Test func invalidArgumentsAreToolErrorsTheModelCanCorrect() throws {
        let server = try MCPServerProcess()
        _ = try server.initialize()
        let cases: [(String, [String: JSONValue], String)] = [
            ("audit", [:], "give at least one source: an App Store Connect app id, a .storekit file or a RevenueCat project id"),
            ("audit", ["appid": .string("1")], "unknown argument appid for audit. Known arguments: app_id, locales, min_severity, revenuecat_app_id, revenuecat_project_id, storekit_path, territory."),
            ("audit", ["app_id": .integer(1)], "app_id must be a string."),
            ("audit", ["storekit_path": .string(storeKit), "locales": .string("en-US")], "locales must be an array of strings."),
            ("audit", ["storekit_path": .string(storeKit), "min_severity": .string("fatal")], "min_severity must be info, warning or error."),
            ("audit", ["storekit_path": .string(storeKit), "territory": .string("United States")], "the territory must be a three-letter code, such as USA"),
            ("audit", ["storekit_path": .string("/tmp/nothing.json")], "/tmp/nothing.json: not a .storekit file"),
            ("list_products", [:], "list_products needs the argument source."),
            ("list_products", ["source": .string("google_play")], "source must be app_store_connect, storekit or revenuecat."),
            ("list_products", ["source": .string("app_store_connect")], "app_id is required for the App Store Connect source"),
            ("explain_finding", ["code": .string("nope")], "code must be one of: \(FindingCode.allCases.map(\.rawValue).joined(separator: ", "))."),
            ("preview_storekit_fix", ["app_id": .string(FakeIDs.app)], "preview_storekit_fix needs the argument storekit_path."),
            ("preview_storekit_fix", ["storekit_path": .string(""), "app_id": .string(FakeIDs.app)], "preview_storekit_fix needs the argument storekit_path."),
            ("preview_storekit_fix", ["storekit_path": .null, "app_id": .string(FakeIDs.app)], "preview_storekit_fix needs the argument storekit_path."),
            ("preview_storekit_fix", ["storekit_path": .string(storeKit), "app_id": .string("")], "preview_storekit_fix needs the argument app_id."),
            ("preview_storekit_fix", ["storekit_path": .string(storeKit), "app_id": .null], "preview_storekit_fix needs the argument app_id."),
            ("apply_storekit_fix", ["token": .null], "apply_storekit_fix needs the argument token."),
            ("audit", ["app_id": .string("999")], "replay: no saved response for GET https://api.appstoreconnect.apple.com/v1/apps/999/subscriptionGroups?limit=200")
        ]
        for (tool, arguments, message) in cases {
            let response = try server.callTool(tool, arguments)
            #expect(response.isToolError, "\(tool) \(arguments)")
            #expect(response.toolText == message)
        }
        #expect(server.close() == 0)
    }

    @Test func credentialsComeOnlyFromTheEnvironment() throws {
        let server = try MCPServerProcess(environment: [:])
        _ = try server.initialize()
        let asc = try server.callTool("audit", ["app_id": .string(FakeIDs.app)])
        #expect(asc.isToolError)
        #expect(asc.toolText == "ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH are not set. Set them in the environment of the process.")
        let rc = try server.callTool("list_products", ["source": .string("revenuecat"), "revenuecat_project_id": .string(FakeIDs.project)])
        #expect(rc.toolText == "REVENUECAT_API_KEY is not set. Set it in the environment of the process.")
        let offline = try server.callTool("list_products", ["source": .string("storekit"), "storekit_path": .string(storeKit)])
        #expect(!offline.isToolError)
        #expect(server.close() == 0)
    }
}

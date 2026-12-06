import Foundation
import MCP
import SubscriptionAudit

enum ToolCatalog {
    static let sourceProperties: [String: Value] = [
        "app_id": .object([
            "type": .string("string"),
            "description": .string("App Store Connect app id, the numeric Apple ID shown under App Information. Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH in the server's environment.")
        ]),
        "storekit_path": .object([
            "type": .string("string"),
            "description": .string("Absolute path to an Xcode StoreKit configuration file (.storekit).")
        ]),
        "revenuecat_project_id": .object([
            "type": .string("string"),
            "description": .string("RevenueCat project id, such as proj1a2b3c4d. Needs REVENUECAT_API_KEY (a v2 secret key) in the server's environment.")
        ]),
        "revenuecat_app_id": .object([
            "type": .string("string"),
            "description": .string("Optional RevenueCat app id: an App Store app when the project has more than one, or a Mac App Store app, which is left out unless named here.")
        ]),
        "territory": .object([
            "type": .string("string"),
            "description": .string("Three-letter App Store territory for prices and introductory offers, such as USA or DEU. Defaults to the .storekit file's storefront, or USA.")
        ])
    ]

    static let codes: Value = .array(FindingCode.allCases.map { .string($0.rawValue) })

    static var tools: [Tool] {
        var auditProperties = sourceProperties
        auditProperties["locales"] = .object([
            "type": .string("array"),
            "items": .object(["type": .string("string")]),
            "description": .string("Locales the app ships, such as [\"en-US\", \"de-DE\"]. Without it the localization check is skipped.")
        ])
        auditProperties["min_severity"] = .object([
            "type": .string("string"),
            "enum": .array([.string("info"), .string("warning"), .string("error")]),
            "description": .string("Leave out findings below this severity. Default info.")
        ])
        var listProperties = sourceProperties
        listProperties["source"] = .object([
            "type": .string("string"),
            "enum": .array(AuditSource.allCases.map { .string($0.rawValue) }),
            "description": .string("Which source to list.")
        ])
        return [
            Tool(
                name: "audit",
                title: "Audit subscription configuration",
                description: "Compares in-app purchases and subscriptions across App Store Connect, a local Xcode .storekit file and RevenueCat, and returns findings. Each finding has a code, a severity, the values from each source side by side and a fix suggestion. Covers product IDs missing in a source, products without an entitlement, offering packages that point to missing products, type, period, introductory offer, free trial and price differences, missing localizations for the given locales, products or groups in a state that blocks sale, and duplicate reference names. Read-only: sends only GET requests. Give at least one source; cross-source checks need two.",
                inputSchema: schema(auditProperties, required: []),
                annotations: .init(title: "Audit subscription configuration", readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true)
            ),
            Tool(
                name: "list_products",
                title: "List products of one source",
                description: "Lists the products of one source as this tool reads them: type, period, group and level, introductory offer, price in the territory, review state, locales, and for RevenueCat the entitlements and offerings. Use it to look at the raw values behind a finding. Read-only.",
                inputSchema: schema(listProperties, required: ["source"]),
                annotations: .init(title: "List products", readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true)
            ),
            Tool(
                name: "explain_finding",
                title: "Explain a finding code",
                description: "Explains one finding code from audit: why it matters for customers and App Review, and how to fix it in App Store Connect, the .storekit file or RevenueCat. Works offline.",
                inputSchema: schema([
                    "code": .object([
                        "type": .string("string"),
                        "enum": codes,
                        "description": .string("The code field of a finding, such as price_mismatch.")
                    ])
                ], required: ["code"]),
                annotations: .init(title: "Explain a finding", readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),
            Tool(
                name: "preview_storekit_fix",
                title: "Preview a .storekit fix",
                description: "Reads App Store Connect and works out how the local .storekit file would change to match it: reference names, family sharing, subscription periods, group levels, localizations, prices and introductory offers when the territory is the file's storefront, and products that are missing from the file. Returns a unified diff and a token, and writes nothing. Show the diff to the user, then call apply_storekit_fix with the token if they agree. Products that exist only in the file are left alone.",
                inputSchema: schema([
                    "storekit_path": sourceProperties["storekit_path"]!,
                    "app_id": sourceProperties["app_id"]!,
                    "territory": sourceProperties["territory"]!
                ], required: ["storekit_path", "app_id"]),
                annotations: .init(title: "Preview a .storekit fix", readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true)
            ),
            Tool(
                name: "apply_storekit_fix",
                title: "Apply a previewed .storekit fix",
                description: "Writes the change that preview_storekit_fix returned, to the local .storekit file only, exactly as previewed. Needs the token from that preview. Refuses when the file changed after the preview. A token works once and expires after 30 minutes. Never writes to App Store Connect or RevenueCat.",
                inputSchema: schema([
                    "token": .object([
                        "type": .string("string"),
                        "description": .string("The token from preview_storekit_fix.")
                    ])
                ], required: ["token"]),
                annotations: .init(title: "Apply a .storekit fix", readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)
            )
        ]
    }

    static func schema(_ properties: [String: Value], required: [String]) -> Value {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": .bool(false)
        ])
    }
}

func textContent(_ text: String) -> Tool.Content {
    .text(text: text, annotations: nil, _meta: nil)
}

struct ToolInputError: Error {
    let message: String
}

struct ToolArguments {
    let values: [String: Value]
    let toolName: String

    init(_ values: [String: Value]?, tool: Tool) throws {
        self.values = values ?? [:]
        self.toolName = tool.name
        let properties = tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]
        let unknown = self.values.keys.filter { properties[$0] == nil }.sorted()
        if !unknown.isEmpty {
            throw ToolInputError(message: "unknown argument\(unknown.count == 1 ? "" : "s") \(unknown.joined(separator: ", ")) for \(tool.name). Known arguments: \(properties.keys.sorted().joined(separator: ", ")).")
        }
    }

    func requiredString(_ name: String) throws -> String {
        guard let text = try string(name) else {
            throw ToolInputError(message: "\(toolName) needs the argument \(name).")
        }
        return text
    }

    func string(_ name: String) throws -> String? {
        guard let value = values[name], value != .null else { return nil }
        guard let text = value.stringValue else {
            throw ToolInputError(message: "\(name) must be a string.")
        }
        return text.isEmpty ? nil : text
    }

    func strings(_ name: String) throws -> [String] {
        guard let value = values[name], value != .null else { return [] }
        guard let items = value.arrayValue else {
            throw ToolInputError(message: "\(name) must be an array of strings.")
        }
        return try items.map { item in
            guard let text = item.stringValue else {
                throw ToolInputError(message: "\(name) must be an array of strings.")
            }
            return text
        }
    }

    var inputs: AuditInputs {
        get throws {
            AuditInputs(
                appID: try string("app_id"),
                storeKitPath: try string("storekit_path"),
                revenueCatProjectID: try string("revenuecat_project_id"),
                revenueCatAppID: try string("revenuecat_app_id"),
                territory: try string("territory"),
                locales: try strings("locales")
            )
        }
    }
}

actor PendingFixes {
    private var plans: [String: (plan: StoreKitFixPlan, created: Date)] = [:]
    private let lifetime: TimeInterval = 30 * 60

    func store(_ plan: StoreKitFixPlan) -> String? {
        guard plan.hasChanges else { return nil }
        let now = Date()
        plans = plans.filter { now.timeIntervalSince($0.value.created) < lifetime }
        let token = (0..<10).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        plans[token] = (plan, now)
        return token
    }

    func take(_ token: String) -> StoreKitFixPlan? {
        guard let entry = plans.removeValue(forKey: token) else { return nil }
        return Date().timeIntervalSince(entry.created) < lifetime ? entry.plan : nil
    }
}

struct PreviewOutput: Codable {
    var path: String
    var changes: [String]
    var skipped: [String]
    var diff: String
    var token: String?
}

struct ApplyOutput: Codable {
    var path: String
    var changes: [String]
}

struct ToolHandler: Sendable {
    let service: AuditService
    let pending: PendingFixes

    func call(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        guard let tool = ToolCatalog.tools.first(where: { $0.name == params.name }) else {
            throw MCPError.invalidParams("Unknown tool: \(params.name)")
        }
        do {
            let arguments = try ToolArguments(params.arguments, tool: tool)
            switch tool.name {
            case "audit":
                let severityText = try arguments.string("min_severity") ?? "info"
                guard let severity = Severity(rawValue: severityText) else {
                    throw ToolInputError(message: "min_severity must be info, warning or error.")
                }
                let report = try await service.audit(try arguments.inputs, minimumSeverity: severity)
                return try CallTool.Result(content: [textContent(ReportText.render(report))], structuredContent: report)
            case "list_products":
                guard let source = AuditSource(rawValue: try arguments.requiredString("source")) else {
                    throw ToolInputError(message: "source must be app_store_connect, storekit or revenuecat.")
                }
                let catalog = try await service.products(source: source, inputs: try arguments.inputs)
                return try CallTool.Result(content: [textContent(ReportText.render(products: catalog))], structuredContent: catalog)
            case "explain_finding":
                guard let code = FindingCode(rawValue: try arguments.requiredString("code")) else {
                    throw ToolInputError(message: "code must be one of: \(FindingCode.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                return try CallTool.Result(content: [textContent(code.explanation.text)], structuredContent: code.explanation)
            case "preview_storekit_fix":
                let plan = try await service.previewStoreKitFix(
                    storeKitPath: try arguments.requiredString("storekit_path"),
                    appID: try arguments.requiredString("app_id"),
                    territory: try arguments.string("territory")
                )
                let token = await pending.store(plan)
                var text = plan.diff.isEmpty ? "" : plan.diff + "\n"
                text += plan.summary
                if let token {
                    text += "\n\nToken: \(token)\nNothing was written. Call apply_storekit_fix with this token to write exactly this diff."
                }
                return try CallTool.Result(
                    content: [textContent(text)],
                    structuredContent: PreviewOutput(path: plan.path, changes: plan.changes, skipped: plan.skipped, diff: plan.diff, token: token)
                )
            default:
                guard let plan = await pending.take(try arguments.requiredString("token")) else {
                    throw ToolInputError(message: "unknown or expired token. Run preview_storekit_fix again and use the token it returns.")
                }
                try StoreKitFixer.apply(plan)
                return try CallTool.Result(
                    content: [textContent("Wrote \(plan.changes.count) change\(plan.changes.count == 1 ? "" : "s") to \(plan.path).")],
                    structuredContent: ApplyOutput(path: plan.path, changes: plan.changes)
                )
            }
        } catch let error as ToolInputError {
            return CallTool.Result(content: [textContent(error.message)], isError: true)
        } catch let error as AuditError {
            return CallTool.Result(content: [textContent(error.description)], isError: true)
        }
    }
}

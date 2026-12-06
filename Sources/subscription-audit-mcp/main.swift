import Foundation
import MCP
import SubscriptionAudit

if CommandLine.arguments.contains("--version") {
    print("subscription-audit-mcp \(SubscriptionAuditVersion.current)")
    exit(0)
}

let service: AuditService
do {
    service = try AuditService()
} catch {
    FileHandle.standardError.write(Data("subscription-audit-mcp: \(error)\n".utf8))
    exit(1)
}

let handler = ToolHandler(service: service, pending: PendingFixes())
let server = Server(
    name: "subscription-audit-mcp",
    version: SubscriptionAuditVersion.current,
    title: "Subscription Audit",
    instructions: """
    Finds drift between App Store Connect, a local Xcode .storekit file and RevenueCat for in-app purchases and subscriptions.
    Start with audit and give every source the user has. Use explain_finding for a code the user asks about, and list_products to show raw values.
    To change the .storekit file, call preview_storekit_fix, show the diff, and call apply_storekit_fix with its token only after the user agrees.
    No tool writes to App Store Connect or RevenueCat.
    """,
    capabilities: .init(tools: .init(listChanged: false))
)

await server.withMethodHandler(ListTools.self) { _ in
    ListTools.Result(tools: ToolCatalog.tools)
}
await server.withMethodHandler(CallTool.self) { params in
    try await handler.call(params)
}

do {
    try await server.start(transport: StdioTransport())
    await server.waitUntilCompleted()
} catch {
    FileHandle.standardError.write(Data("subscription-audit-mcp: \(error)\n".utf8))
    exit(1)
}

import Foundation
import Testing
@testable import SubscriptionAudit

@Suite(.serialized) struct CommandLineTests {
    let cli = Paths.executable("subscription-audit")

    func run(_ arguments: [String], environment: [String: String] = [:]) throws -> ProcessResult {
        try runProcess(cli, arguments, environment: environment)
    }

    @Test func versionAndHelp() throws {
        #expect(try run(["--version"]).output == "subscription-audit \(SubscriptionAuditVersion.current)\n")
        let help = try run(["--help"])
        #expect(help.status == 0)
        #expect(help.output.contains("fix-storekit --storekit FILE --app-id ID"))
        #expect(try run([]).status == 2)
    }

    @Test func auditExitsWithOneWhenThereAreErrors() throws {
        let result = try run(["audit", "--app-id", FakeIDs.app, "--storekit", "Examples/Fernly.storekit", "--replay", "Examples/replay"])
        #expect(result.status == 1)
        #expect(result.output.hasSuffix("4 errors, 6 warnings, 0 info\n"))
        #expect(result.errors.isEmpty)
    }

    @Test func auditExitsWithZeroWithoutErrors() throws {
        let result = try run(["audit", "--storekit", "Examples/Fernly.storekit", "--min-severity", "warning"])
        #expect(result.status == 0)
        #expect(result.output.hasSuffix("0 errors, 1 warning, 0 info\n"))
    }

    @Test func jsonOutputDecodes() throws {
        let result = try run(["audit", "--app-id", FakeIDs.app, "--storekit", "Examples/Fernly.storekit", "--replay", "Examples/replay", "--json"])
        let report = try JSONDecoder().decode(AuditReport.self, from: Data(result.output.utf8))
        #expect(report.errors == 4)
        #expect(report.findings.count == 10)
        let products = try run(["products", "--source", "revenuecat", "--revenuecat-project", FakeIDs.project, "--replay", "Examples/replay", "--json"])
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(products.output.utf8))
        #expect(catalog.offerings.count == 2)
    }

    @Test func replayDirectoryCanComeFromTheEnvironment() throws {
        let result = try run(["products", "--source", "app-store-connect", "--app-id", FakeIDs.app], environment: ["SUBSCRIPTION_AUDIT_REPLAY": Paths.replay.path])
        #expect(result.status == 0)
        #expect(result.output.hasPrefix("App Store Connect: app 1234567890, 5 products"))
    }

    @Test func usageErrorsExitWithTwo() throws {
        let cases: [([String], String)] = [
            (["audit"], "error: give at least one source: an App Store Connect app id, a .storekit file or a RevenueCat project id\n"),
            (["audit", "--storekit"], "error: --storekit needs a value\n"),
            (["audit", "--frobnicate"], "error: unknown option --frobnicate\n"),
            (["audit", "--app-id", FakeIDs.app], "error: ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH are not set. Set them in the environment of the process.\n"),
            (["products", "--source", "play"], "error: --source must be app-store-connect, storekit or revenuecat\n"),
            (["explain", "nope"], "error: unknown finding code nope. Run subscription-audit explain to list the codes.\n"),
            (["fix-storekit", "--storekit", "Examples/Fernly.storekit"], "error: fix-storekit needs --storekit and --app-id\n"),
            (["deploy"], "error: unknown command deploy. Run subscription-audit --help.\n")
        ]
        for (arguments, message) in cases {
            let result = try run(arguments)
            #expect(result.status == 2, "\(arguments)")
            #expect(result.errors == message)
            #expect(result.output.isEmpty)
        }
    }

    @Test func explainListsEveryCode() throws {
        let result = try run(["explain"])
        #expect(result.output.split(separator: "\n").count == FindingCode.allCases.count)
        #expect(try run(["explain", "blocked_state"]).output.hasPrefix("blocked_state: The product or group is in a state that stops it from being sold\n"))
    }

    @Test func fixStoreKitNeedsTheTokenFromThePreview() throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let original = try String(contentsOf: copy, encoding: .utf8)
        let base = ["fix-storekit", "--storekit", copy.path, "--app-id", FakeIDs.app, "--replay", "Examples/replay"]

        let preview = try run(base)
        #expect(preview.status == 0)
        let token = try #require(preview.output.components(separatedBy: "--apply ").last?.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(token.count == 20)
        #expect(try String(contentsOf: copy, encoding: .utf8) == original)

        let wrong = try run(base + ["--apply", "deadbeef"])
        #expect(wrong.status == 2)
        #expect(try String(contentsOf: copy, encoding: .utf8) == original)

        let applied = try run(base + ["--apply", token])
        #expect(applied.status == 0)
        #expect(applied.output == "Wrote 14 changes to \(copy.path).\n")

        let after = try run(base)
        #expect(after.output.hasPrefix("Fernly.storekit already matches App Store Connect. Nothing to write.\n"))
    }

    @Test func theSuggestedApplyCommandQuotesPathsWithSpaces() throws {
        let copy = try Paths.temporaryCopy(of: Paths.storeKit, name: "My Products.storekit")
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let preview = try run(["fix-storekit", "--storekit", copy.path, "--app-id", FakeIDs.app, "--replay", "Examples/replay"])
        let prefix = "To write this change: subscription-audit "
        let line = try #require(preview.output.components(separatedBy: "\n").first { $0.hasPrefix(prefix) })
        #expect(line.contains("--storekit '\(copy.path)' --app-id \(FakeIDs.app) --replay Examples/replay --apply "))
        let words = try runProcess(URL(fileURLWithPath: "/bin/sh"), ["-c", "for word in \(line.dropFirst(prefix.count)); do printf '%s\\n' \"$word\"; done"])
        let arguments = words.output.split(separator: "\n").map(String.init)
        #expect(arguments.contains(copy.path))
        let applied = try run(arguments)
        #expect(applied.output == "Wrote 14 changes to \(copy.path).\n")
    }

    @Test func readmeExamplesMatchTheRealOutput() throws {
        let readme = try String(contentsOf: Paths.packageRoot.appendingPathComponent("README.md"), encoding: .utf8)
        let blocks = readme.components(separatedBy: "```text\n").dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
        let examples = blocks.filter { $0.hasPrefix("$ subscription-audit ") }
        #expect(examples.count >= 2)
        for example in examples {
            let lines = example.components(separatedBy: "\n")
            let arguments = lines[0].dropFirst("$ subscription-audit ".count).split(separator: " ").map(String.init)
            let result = try run(arguments)
            let expected = lines.dropFirst().joined(separator: "\n")
            #expect(result.output.trimmingCharacters(in: .newlines) == expected, "\(lines[0])")
        }
    }
}

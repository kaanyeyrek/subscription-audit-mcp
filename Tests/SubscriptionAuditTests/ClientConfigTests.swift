import Foundation
import Testing
@testable import SubscriptionAudit

struct ClientLaunch: CustomStringConvertible {
    let heading: String
    let source: String
    let command: String
    let arguments: [String]
    let environment: [String: String]

    var description: String { "\(heading): \(source)" }
}

enum ClientConfig {
    static let tools = ["audit", "list_products", "explain_finding", "preview_storekit_fix", "apply_storekit_fix"]
    static let keyNames = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH", "REVENUECAT_API_KEY"]
    static let clients = ["Claude Code", "Claude Desktop", "Codex CLI", "Cursor", "VS Code", "Gemini CLI"]
    static let home = NSTemporaryDirectory()
    static let fakeValues = [
        "ASC_KEY_ID": FakeIDs.keyID,
        "ASC_ISSUER_ID": FakeIDs.issuer,
        "ASC_KEY_PATH": home + "subscription-audit-missing/AuthKey_\(FakeIDs.keyID).p8",
        "REVENUECAT_API_KEY": "sk_test_not_a_key"
    ]
    static let launcher = Paths.packageRoot.appendingPathComponent("scripts/start-server.sh").path
    static let root = Paths.packageRoot.resolvingSymlinksInPath().path

    static func readme() throws -> String {
        try String(contentsOf: Paths.packageRoot.appendingPathComponent("README.md"), encoding: .utf8)
    }

    static func json(_ relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Paths.packageRoot.appendingPathComponent(relativePath))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any], "\(relativePath)")
    }

    static func snippets() throws -> [(heading: String, language: String, body: String)] {
        let text = try readme()
        let start = try #require(text.range(of: "\n## Installation\n"))
        let end = try #require(text.range(of: "\n## Tools\n"))
        var result: [(heading: String, language: String, body: String)] = []
        var heading = ""
        var fence: (language: String, lines: [String])?
        for line in text[start.upperBound..<end.lowerBound].split(separator: "\n", omittingEmptySubsequences: false) {
            if var open = fence {
                if line == "```" {
                    result.append((heading, open.language, open.lines.joined(separator: "\n")))
                    fence = nil
                } else {
                    open.lines.append(String(line))
                    fence = open
                }
            } else if line.hasPrefix("```") {
                fence = (String(line.dropFirst(3)), [])
            } else if line.hasPrefix("#") {
                heading = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }

    static func shellWords(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var inWord = false
        for character in line {
            if let open = quote {
                if character == open {
                    quote = nil
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
                inWord = true
            } else if character == " " {
                if inWord {
                    words.append(current)
                    current = ""
                    inWord = false
                }
            } else {
                current.append(character)
                inWord = true
            }
        }
        if inWord {
            words.append(current)
        }
        return words
    }

    static func launches() throws -> [ClientLaunch] {
        var result: [ClientLaunch] = []
        for snippet in try snippets() {
            switch snippet.language {
            case "json":
                let object = try #require(try JSONSerialization.jsonObject(with: Data(snippet.body.utf8)) as? [String: Any], "\(snippet.heading)")
                let typed = object["servers"] != nil
                let servers = try #require((object["mcpServers"] ?? object["servers"]) as? [String: [String: Any]], "\(snippet.heading)")
                for (name, server) in servers {
                    if typed {
                        #expect(server["type"] as? String == "stdio", "\(snippet.heading)")
                    }
                    result.append(ClientLaunch(
                        heading: snippet.heading,
                        source: "json \(name)",
                        command: try #require(server["command"] as? String, "\(snippet.heading)"),
                        arguments: server["args"] as? [String] ?? [],
                        environment: server["env"] as? [String: String] ?? [:]
                    ))
                }
            case "toml":
                var command: String?
                var forwarded: [String] = []
                var table = ""
                for line in snippet.body.split(separator: "\n") {
                    if line.hasPrefix("[") {
                        table = String(line)
                        continue
                    }
                    let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if parts.first == "command" {
                        command = String(parts[1].dropFirst().dropLast())
                    } else if parts.first == "env_vars" {
                        forwarded = try #require(try JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as? [String])
                    }
                }
                #expect(table == "[mcp_servers.subscription-audit]", "\(snippet.heading)")
                result.append(ClientLaunch(
                    heading: snippet.heading,
                    source: "toml",
                    command: try #require(command, "\(snippet.heading)"),
                    arguments: [],
                    environment: Dictionary(uniqueKeysWithValues: forwarded.map { ($0, "$\($0)") })
                ))
            case "sh":
                for line in snippet.body.replacingOccurrences(of: "\\\n", with: " ").split(separator: "\n").map(String.init) {
                    let words = shellWords(line)
                    guard words.count > 3, ["claude", "codex", "gemini"].contains(words[0]), words[1] == "mcp", words[2] == "add" else { continue }
                    var environment: [String: String] = [:]
                    var positional: [String] = []
                    var index = 3
                    while index < words.count {
                        let word = words[index]
                        if word == "--" {
                            positional += words[(index + 1)...]
                            break
                        } else if ["-e", "--env"].contains(word) {
                            let pair = words[index + 1].split(separator: "=", maxSplits: 1).map(String.init)
                            environment[pair[0]] = pair[1]
                            index += 2
                        } else if ["-s", "--scope", "-t", "--transport"].contains(word) {
                            index += 2
                        } else {
                            positional.append(word)
                            index += 1
                        }
                    }
                    #expect(positional.count >= 2, "\(line)")
                    result.append(ClientLaunch(heading: snippet.heading, source: words[0], command: positional[1], arguments: Array(positional.dropFirst(2)), environment: environment))
                }
            default:
                continue
            }
        }
        return result
    }

    static func resolve(_ value: String, name: String) -> String {
        if value.hasPrefix("${input:") || value == "$\(name)" || value == "${\(name)}" {
            return fakeValues[name] ?? ""
        }
        if value.wholeMatch(of: #/\$\{?[A-Z_]+\}?/#) != nil {
            return ""
        }
        return value
            .replacingOccurrences(of: "$HOME/", with: home)
            .replacingOccurrences(of: "$PWD", with: Paths.packageRoot.path)
    }

    static func toolNames(_ server: MCPServerProcess) throws -> [String] {
        _ = try server.initialize()
        let list = try server.request("tools/list")
        return try #require(list["result"]?["tools"]?.arrayValue).compactMap { $0["name"]?.stringValue }
    }

    static func pluginEnvironment(_ options: [String: String]) throws -> [String: String] {
        let config = try json(".mcp.json")
        let servers = try #require(config["mcpServers"] as? [String: [String: Any]])
        let templates = try #require(servers["subscription-audit"]?["env"] as? [String: String])
        var environment: [String: String] = [:]
        for (name, template) in templates {
            let match = try #require(template.wholeMatch(of: #/\$\{user_config\.([a-z_]+)\}/#), "\(name)")
            environment[name] = options[String(match.1)] ?? ""
        }
        return environment
    }

    static func printedEnvironment(_ environment: [String: String]) throws -> [String: String] {
        let result = try runProcess(URL(fileURLWithPath: "/bin/sh"), [launcher], environment: environment.merging(["SUBSCRIPTION_AUDIT_MCP_BIN": "/usr/bin/env"]) { $1 })
        #expect(result.status == 0, "\(result.errors)")
        var printed: [String: String] = [:]
        for line in result.output.split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
            printed[pair[0]] = pair.count == 2 ? pair[1] : ""
        }
        return printed
    }
}

@Suite(.serialized) struct ClientConfigTests {
    @Test func everyClientSnippetStartsTheServerAndPassesTheKeysItNames() throws {
        let launches = try ClientConfig.launches()
        let headings = Set(launches.map(\.heading))
        for client in ClientConfig.clients + ["Try it without keys"] {
            #expect(headings.contains(client), "no server snippet under \(client): \(headings.sorted())")
        }
        #expect(launches.count >= 9, "\(launches)")
        let binary = Paths.executable("subscription-audit-mcp")
        for launch in launches {
            #expect(launch.command.hasSuffix("/.local/bin/subscription-audit-mcp") || launch.command.hasSuffix("/.build/release/subscription-audit-mcp"), "\(launch)")
            #expect(launch.arguments.isEmpty, "\(launch)")
            let replaying = launch.heading == "Try it without keys"
            let expectedNames = replaying ? [AuditService.replayEnvironmentKey] : ClientConfig.keyNames
            #expect(launch.environment.keys.sorted() == expectedNames.sorted(), "\(launch)")

            var environment: [String: String] = [:]
            for (name, value) in launch.environment {
                environment[name] = ClientConfig.resolve(value, name: name)
            }
            if let path = environment["ASC_KEY_PATH"] {
                try #require(!FileManager.default.fileExists(atPath: NSString(string: path).expandingTildeInPath), "\(launch) names a key file that exists")
            }
            let server = try MCPServerProcess(executable: binary, environment: environment)
            #expect(try ClientConfig.toolNames(server) == ClientConfig.tools, "\(launch)")
            if replaying {
                let audit = try server.callTool("audit", [
                    "app_id": .string(FakeIDs.app),
                    "storekit_path": .string(Paths.storeKit.path),
                    "revenuecat_project_id": .string(FakeIDs.project)
                ])
                #expect(!audit.isToolError, "\(launch): \(audit.toolText)")
            } else {
                let audit = try server.callTool("audit", ["app_id": .string(FakeIDs.app)])
                #expect(audit.isToolError, "\(launch)")
                #expect(audit.toolText.contains("cannot read the key file named by ASC_KEY_PATH"), "\(launch): \(audit.toolText)")
            }
            #expect(server.close() == 0, "\(launch)")
        }
    }

    @Test func pluginManifestsAgreeWithTheServerAndTheReadme() throws {
        let plugin = try ClientConfig.json(".claude-plugin/plugin.json")
        let marketplace = try ClientConfig.json(".claude-plugin/marketplace.json")
        #expect(plugin["name"] as? String == "subscription-audit")
        #expect(plugin["version"] as? String == SubscriptionAuditVersion.current)
        #expect(plugin["repository"] as? String == "https://github.com/kaanyeyrek/subscription-audit-mcp")
        #expect(plugin["license"] as? String == "MIT")
        #expect((plugin["network"] as? [String: Any])?["hosts"] as? [String] == ["api.appstoreconnect.apple.com", "api.revenuecat.com"])
        #expect(marketplace["name"] as? String == "subscription-audit-mcp")
        let entries = try #require(marketplace["plugins"] as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(entries.first?["name"] as? String == plugin["name"] as? String)
        #expect(entries.first?["source"] as? String == "./")
        #expect(entries.first?["version"] == nil)

        let options = try #require(plugin["userConfig"] as? [String: [String: Any]])
        #expect(options.keys.sorted() == ["asc_issuer_id", "asc_key_id", "asc_key_path", "revenuecat_api_key", "sample_data"])
        #expect(options.values.allSatisfy { $0["required"] == nil })
        #expect(options["revenuecat_api_key"]?["sensitive"] as? Bool == true)
        #expect(options["asc_key_path"]?["type"] as? String == "file")
        #expect(options["sample_data"]?["type"] as? String == "boolean")
        let readme = try ClientConfig.readme()
        for option in options.values {
            let title = try #require(option["title"] as? String)
            #expect(readme.contains("| \(title) | "), "\(title)")
        }
        for command in [
            "/plugin marketplace add kaanyeyrek/subscription-audit-mcp",
            "/plugin install subscription-audit@subscription-audit-mcp",
            "`/plugin install subscription-audit --marketplace kaanyeyrek/subscription-audit-mcp`",
            "`/plugin configure subscription-audit@subscription-audit-mcp`"
        ] {
            #expect(readme.contains(command), "\(command)")
        }
    }

    @Test func pluginOptionsWinAndEmptyOptionsKeepTheEnvironment() throws {
        let declared = try #require(try ClientConfig.json(".claude-plugin/plugin.json")["userConfig"] as? [String: Any])
        let servers = try #require(try ClientConfig.json(".mcp.json")["mcpServers"] as? [String: [String: Any]])
        let referenced = (servers["subscription-audit"]?["env"] as? [String: String] ?? [:]).values.compactMap { $0.wholeMatch(of: #/\$\{user_config\.([a-z_]+)\}/#).map { String($0.1) } }
        #expect(referenced.sorted() == declared.keys.sorted())
        let filled = try ClientConfig.printedEnvironment(try ClientConfig.pluginEnvironment([
            "asc_key_id": "OPTIONKEY1",
            "asc_key_path": "/missing/AuthKey_OPTIONKEY1.p8",
            "sample_data": "false"
        ]).merging([
            "ASC_KEY_ID": "SHELLKEY12",
            "ASC_ISSUER_ID": "shell-issuer",
            "REVENUECAT_API_KEY": "sk_shell_not_a_key"
        ]) { $1 })
        #expect(filled["ASC_KEY_ID"] == "OPTIONKEY1")
        #expect(filled["ASC_ISSUER_ID"] == "shell-issuer")
        #expect(filled["ASC_KEY_PATH"] == "/missing/AuthKey_OPTIONKEY1.p8")
        #expect(filled["REVENUECAT_API_KEY"] == "sk_shell_not_a_key")
        #expect(filled[AuditService.replayEnvironmentKey] == nil)
        #expect(filled.keys.filter { $0.hasPrefix("SUBSCRIPTION_AUDIT_PLUGIN_") }.isEmpty)

        let empty = try ClientConfig.printedEnvironment(try ClientConfig.pluginEnvironment(["sample_data": "true"]))
        for name in ClientConfig.keyNames {
            #expect(empty[name] == nil, "\(name)")
        }
        #expect(empty[AuditService.replayEnvironmentKey] == ClientConfig.root + "/Examples/replay")
        #expect(empty.keys.filter { $0.hasPrefix("SUBSCRIPTION_AUDIT_PLUGIN_") }.isEmpty)
    }

    @Test func pluginServerAnswersFromTheSampleDataThroughTheLauncher() throws {
        let config = try ClientConfig.json(".mcp.json")
        let servers = try #require(config["mcpServers"] as? [String: [String: Any]])
        #expect(Array(servers.keys) == ["subscription-audit"])
        #expect(servers["subscription-audit"]?["command"] as? String == "sh")
        let arguments = try #require(servers["subscription-audit"]?["args"] as? [String])
        #expect(arguments == ["${CLAUDE_PLUGIN_ROOT}/scripts/start-server.sh"])
        let resolved = arguments.map { $0.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: ClientConfig.root) }

        let environment = try ClientConfig.pluginEnvironment(["sample_data": "true"]).merging([
            "CLAUDE_PLUGIN_ROOT": ClientConfig.root,
            "SUBSCRIPTION_AUDIT_MCP_BIN": Paths.executable("subscription-audit-mcp").path
        ]) { $1 }
        let server = try MCPServerProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: resolved, environment: environment)
        #expect(try ClientConfig.toolNames(server) == ClientConfig.tools)
        let audit = try server.callTool("audit", [
            "app_id": .string(FakeIDs.app),
            "storekit_path": .string(Paths.storeKit.path),
            "revenuecat_project_id": .string(FakeIDs.project),
            "locales": .array([.string("en-US"), .string("de-DE"), .string("tr")])
        ])
        #expect(!audit.isToolError, "\(audit.toolText)")
        #expect(audit.toolText.hasSuffix("7 errors, 13 warnings, 0 info"))
        #expect(server.close() == 0)
    }

    @Test func launcherRunsTheBuildItMadeForThisCopyWithoutRebuilding() throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("subscription-audit-launcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }
        let release = data.appendingPathComponent("build/release")
        try FileManager.default.createDirectory(at: release, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: release.appendingPathComponent("subscription-audit-mcp"), withDestinationURL: Paths.executable("subscription-audit-mcp"))
        try Data((ClientConfig.root + "\n").utf8).write(to: data.appendingPathComponent("build/subscription-audit-mcp.source"))

        let result = try runProcess(URL(fileURLWithPath: "/bin/sh"), [ClientConfig.launcher, "--version"], environment: ["CLAUDE_PLUGIN_DATA": data.path])
        #expect(result.status == 0)
        #expect(result.output == "subscription-audit-mcp \(SubscriptionAuditVersion.current)\n")
        #expect(result.errors.isEmpty, "\(result.errors)")
    }

    @Test func launcherRebuildsWhenASourceIsNewerThanItsBuild() throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("subscription-audit-launcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }
        let release = data.appendingPathComponent("build/release")
        let tools = data.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: release, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        for tool in ["dirname", "find", "head", "tail", "mkdir"] {
            try FileManager.default.createSymbolicLink(at: tools.appendingPathComponent(tool), withDestinationURL: URL(fileURLWithPath: "/usr/bin/\(tool)"))
        }
        try FileManager.default.createSymbolicLink(at: release.appendingPathComponent("subscription-audit-mcp"), withDestinationURL: Paths.executable("subscription-audit-mcp"))
        let stamp = data.appendingPathComponent("build/subscription-audit-mcp.source")
        try Data((ClientConfig.root + "\n").utf8).write(to: stamp)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 946_684_800)], ofItemAtPath: stamp.path)

        let result = try runProcess(URL(fileURLWithPath: "/bin/sh"), [ClientConfig.launcher, "--version"], environment: ["CLAUDE_PLUGIN_DATA": data.path, "PATH": tools.path + ":/bin"])
        #expect(result.status == 1)
        #expect(result.output.isEmpty)
        #expect(result.errors.contains("building the server needs Swift 6.1 or later"), "\(result.errors)")
    }

    @Test func skillNamesOnlyToolsArgumentsCodesAndOptionsThatExist() throws {
        let server = try MCPServerProcess()
        _ = try server.initialize()
        let tools = try #require(try server.request("tools/list")["result"]?["tools"]?.arrayValue)
        #expect(server.close() == 0)
        var known = Set(tools.compactMap { $0["name"]?.stringValue })
        for tool in tools {
            known.formUnion(tool["inputSchema"]?["properties"]?.objectValue?.keys ?? [])
        }
        known.formUnion(FindingCode.allCases.map(\.rawValue))
        let pluginOptions = try #require(try ClientConfig.json(".claude-plugin/plugin.json")["userConfig"] as? [String: Any])
        known.formUnion(pluginOptions.keys)

        let directory = Paths.packageRoot.appendingPathComponent("skills")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }
        #expect(names == ["subscription-audit"])
        let text = try String(contentsOf: directory.appendingPathComponent("subscription-audit/SKILL.md"), encoding: .utf8)
        #expect(text.hasPrefix("---\nname: subscription-audit\ndescription: "))
        let frontmatter = try #require(text.dropFirst(4).components(separatedBy: "\n---\n").first)
        let description = try #require(frontmatter.split(separator: "\n").first { $0.hasPrefix("description: ") })
        #expect(description.count > 100 && description.count < 1_536)
        var mentioned = Set<String>()
        for match in text.matches(of: #/`([a-z]+(?:_[a-z]+)+)`/#) {
            mentioned.insert(String(match.1))
        }
        #expect(mentioned.isSuperset(of: ["explain_finding", "preview_storekit_fix", "apply_storekit_fix"]))
        #expect(mentioned.subtracting(known).isEmpty, "the skill names \(mentioned.subtracting(known).sorted())")
        #expect(text.contains("\"${CLAUDE_PLUGIN_ROOT}/scripts/start-server.sh\" --version"))
        #expect(text.contains("`/plugin configure subscription-audit@subscription-audit-mcp`"))
    }

    @Test func bundleManifestAndRegistryEntryMatchTheServer() throws {
        let version = SubscriptionAuditVersion.current
        let manifest = try ClientConfig.json("mcpb/manifest.json")
        #expect(manifest["manifest_version"] as? String == "0.3")
        #expect(manifest["name"] as? String == "subscription-audit-mcp")
        #expect(manifest["version"] as? String == version)
        let server = try #require(manifest["server"] as? [String: Any])
        #expect(server["type"] as? String == "binary")
        #expect(server["entry_point"] as? String == "server/subscription-audit-mcp")
        let launch = try #require(server["mcp_config"] as? [String: Any])
        #expect(launch["command"] as? String == "${__dirname}/server/subscription-audit-mcp")
        #expect((manifest["compatibility"] as? [String: Any])?["platforms"] as? [String] == ["darwin"])
        #expect((manifest["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } == ClientConfig.tools)

        let options = try #require(manifest["user_config"] as? [String: [String: Any]])
        #expect(launch["env"] as? [String: String] == [
            "ASC_KEY_ID": "${user_config.asc_key_id}",
            "ASC_ISSUER_ID": "${user_config.asc_issuer_id}",
            "ASC_KEY_PATH": "${user_config.asc_key_path}",
            "REVENUECAT_API_KEY": "${user_config.revenuecat_api_key}"
        ])
        #expect(options.keys.sorted() == ["asc_issuer_id", "asc_key_id", "asc_key_path", "revenuecat_api_key"])
        for (key, option) in options {
            #expect(option["required"] as? Bool == false, "\(key)")
            #expect(option["default"] as? String == "", "\(key)")
        }
        #expect(options["revenuecat_api_key"]?["sensitive"] as? Bool == true)
        #expect(options["asc_key_path"]?["type"] as? String == "file")

        let entry = try ClientConfig.json("server.json")
        #expect(entry["$schema"] as? String == "https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json")
        let name = try #require(entry["name"] as? String)
        #expect(name == "io.github.kaanyeyrek/subscription-audit-mcp")
        #expect(name.wholeMatch(of: #/[a-zA-Z0-9.-]+\/[a-zA-Z0-9._-]+/#) != nil)
        #expect(entry["version"] as? String == version)
        let description = try #require(entry["description"] as? String)
        #expect((1...100).contains(description.count), "\(description.count) characters")
        #expect((entry["repository"] as? [String: Any])?["url"] as? String == "https://github.com/kaanyeyrek/subscription-audit-mcp")
        let packages = try #require(entry["packages"] as? [[String: Any]])
        #expect(packages.count == 1)
        let package = try #require(packages.first)
        #expect(package["registryType"] as? String == "mcpb")
        #expect(package["version"] as? String == version)
        #expect(package["identifier"] as? String == "https://github.com/kaanyeyrek/subscription-audit-mcp/releases/download/\(version)/subscription-audit-mcp-\(version).mcpb")
        #expect((package["fileSha256"] as? String)?.wholeMatch(of: #/[0-9a-f]{64}/#) != nil)
        #expect((package["transport"] as? [String: Any])?["type"] as? String == "stdio")
        let variables = try #require(package["environmentVariables"] as? [[String: Any]])
        #expect(variables.compactMap { $0["name"] as? String } == ClientConfig.keyNames)
        #expect(variables.filter { $0["isSecret"] as? Bool == true }.compactMap { $0["name"] as? String } == ["REVENUECAT_API_KEY"])
        #expect(variables.allSatisfy { $0["isRequired"] as? Bool == false })
        #expect(variables.first { $0["name"] as? String == "ASC_KEY_PATH" }?["format"] as? String == "filepath")
    }
}

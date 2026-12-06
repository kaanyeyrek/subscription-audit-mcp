import Foundation
import SubscriptionAudit

let usage = """
subscription-audit \(SubscriptionAuditVersion.current)
Compares in-app purchases and subscriptions in App Store Connect, an Xcode
StoreKit configuration file and RevenueCat. Reads only; the one write is
fix-storekit --apply, and it only writes the local .storekit file.

Usage:
  subscription-audit audit [sources] [--locales LIST] [--min-severity LEVEL] [--json]
  subscription-audit products --source NAME [sources] [--json]
  subscription-audit explain [CODE]
  subscription-audit fix-storekit --storekit FILE --app-id ID [--territory CODE] [--apply TOKEN]

Sources:
  --app-id ID               App Store Connect app id (the numeric Apple ID).
                            Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH.
  --storekit FILE           Xcode StoreKit configuration file (.storekit)
  --revenuecat-project ID   RevenueCat project id. Needs REVENUECAT_API_KEY.
  --revenuecat-app ID       Only compare this RevenueCat app (App Store or
                            Mac App Store)
  --territory CODE          Territory for prices, such as USA. Defaults to the
                            .storekit file's storefront, or USA.
  --replay DIR              Answer API requests from saved responses in DIR

Options:
  --locales LIST            Locales the app ships, such as en-US,de-DE
  --min-severity LEVEL      info, warning or error (default info)
  --source NAME             app-store-connect, storekit or revenuecat
  --json                    Print JSON instead of text

Exit codes: 0 no error findings, 1 error findings, 2 the command could not run.
"""

struct Arguments {
    var command = ""
    var values: [String: String] = [:]
    var flags: Set<String> = []
    var positional: [String] = []

    static let valueOptions: Set<String> = [
        "--app-id", "--storekit", "--revenuecat-project", "--revenuecat-app", "--territory",
        "--replay", "--locales", "--min-severity", "--source", "--apply"
    ]
    static let flagOptions: Set<String> = ["--json", "--help", "-h", "--version"]

    init(_ arguments: [String]) throws {
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if Self.valueOptions.contains(argument) {
                guard let value = iterator.next() else {
                    throw AuditError.invalidArgument("\(argument) needs a value")
                }
                values[argument] = value
            } else if Self.flagOptions.contains(argument) {
                flags.insert(argument)
            } else if argument.hasPrefix("-") {
                throw AuditError.invalidArgument("unknown option \(argument)")
            } else if command.isEmpty {
                command = argument
            } else {
                positional.append(argument)
            }
        }
    }

    var inputs: AuditInputs {
        AuditInputs(
            appID: values["--app-id"],
            storeKitPath: values["--storekit"],
            revenueCatProjectID: values["--revenuecat-project"],
            revenueCatAppID: values["--revenuecat-app"],
            territory: values["--territory"],
            locales: values["--locales"].map(AuditService.locales) ?? []
        )
    }
}

func shellQuoted(_ value: String) -> String {
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:=,+@%")
    if !value.isEmpty, value.unicodeScalars.allSatisfy(safe.contains) {
        return value
    }
    return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func printJSON<Value: Encodable>(_ value: Value) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func run(_ arguments: Arguments) async throws -> Int32 {
    if arguments.flags.contains("--version") {
        print("subscription-audit \(SubscriptionAuditVersion.current)")
        return 0
    }
    if arguments.flags.contains("--help") || arguments.flags.contains("-h") || arguments.command.isEmpty {
        print(usage)
        return arguments.command.isEmpty && !arguments.flags.contains("--help") && !arguments.flags.contains("-h") ? 2 : 0
    }
    switch arguments.command {
    case "audit":
        let severityText = arguments.values["--min-severity"] ?? "info"
        guard let severity = Severity(rawValue: severityText) else {
            throw AuditError.invalidArgument("--min-severity must be info, warning or error")
        }
        let service = try AuditService(replayDirectory: arguments.values["--replay"])
        let report = try await service.audit(arguments.inputs, minimumSeverity: severity)
        if arguments.flags.contains("--json") {
            try printJSON(report)
        } else {
            print(ReportText.render(report))
        }
        return report.hasErrors ? 1 : 0
    case "products":
        let names: [String: AuditSource] = ["app-store-connect": .appStoreConnect, "storekit": .storeKit, "revenuecat": .revenueCat]
        guard let name = arguments.values["--source"], let source = names[name] else {
            throw AuditError.invalidArgument("--source must be app-store-connect, storekit or revenuecat")
        }
        let service = try AuditService(replayDirectory: arguments.values["--replay"])
        let catalog = try await service.products(source: source, inputs: arguments.inputs)
        if arguments.flags.contains("--json") {
            try printJSON(catalog)
        } else {
            print(ReportText.render(products: catalog))
        }
        return 0
    case "explain":
        guard let code = arguments.positional.first else {
            print(FindingCode.allCases.map { "\($0.rawValue): \($0.explanation.title)" }.joined(separator: "\n"))
            return 0
        }
        guard let finding = FindingCode(rawValue: code) else {
            throw AuditError.invalidArgument("unknown finding code \(code). Run subscription-audit explain to list the codes.")
        }
        print(finding.explanation.text)
        return 0
    case "fix-storekit":
        guard let path = arguments.values["--storekit"], let appID = arguments.values["--app-id"] else {
            throw AuditError.invalidArgument("fix-storekit needs --storekit and --app-id")
        }
        let service = try AuditService(replayDirectory: arguments.values["--replay"])
        let plan = try await service.previewStoreKitFix(storeKitPath: path, appID: appID, territory: arguments.values["--territory"])
        if let token = arguments.values["--apply"] {
            guard plan.hasChanges else {
                print(plan.summary(showing: path))
                return 0
            }
            guard plan.token == token else {
                throw AuditError.fix("the change is no longer the one this token was made for. Run fix-storekit without --apply and review the new diff.")
            }
            try StoreKitFixer.apply(plan)
            print("Wrote \(plan.changes.count) change\(plan.changes.count == 1 ? "" : "s") to \(path).")
            return 0
        }
        if !plan.diff.isEmpty {
            print(plan.diff, terminator: "")
        }
        print(plan.summary(showing: path))
        if let token = plan.token {
            print("")
            var command = "subscription-audit fix-storekit --storekit \(shellQuoted(path)) --app-id \(shellQuoted(appID))"
            for option in ["--territory", "--replay"] {
                if let value = arguments.values[option] {
                    command += " \(option) \(shellQuoted(value))"
                }
            }
            print("To write this change: \(command) --apply \(token)")
        }
        return 0
    default:
        throw AuditError.invalidArgument("unknown command \(arguments.command). Run subscription-audit --help.")
    }
}

do {
    let arguments = try Arguments(Array(CommandLine.arguments.dropFirst()))
    exit(try await run(arguments))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(2)
}

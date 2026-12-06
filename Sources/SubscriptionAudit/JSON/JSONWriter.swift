import Foundation

public struct JSONFormat: Sendable, Equatable {
    public var expandedEmptyContainers: Bool
    public var escapesSlashes: Bool
    public var trailingNewline: Bool

    public init(expandedEmptyContainers: Bool, escapesSlashes: Bool, trailingNewline: Bool) {
        self.expandedEmptyContainers = expandedEmptyContainers
        self.escapesSlashes = escapesSlashes
        self.trailingNewline = trailingNewline
    }

    public static let xcode = JSONFormat(expandedEmptyContainers: false, escapesSlashes: true, trailingNewline: true)
}

struct JSONWriter {
    let format: JSONFormat

    func write(_ value: JSONValue) -> String {
        var output = ""
        append(value, indent: "", to: &output)
        if format.trailingNewline {
            output += "\n"
        }
        return output
    }

    func writeCompact(_ value: JSONValue) -> String {
        var output = ""
        appendCompact(value, to: &output)
        return output
    }

    private func appendCompact(_ value: JSONValue, to output: inout String) {
        switch value {
        case .array(let items):
            output += "["
            for (offset, item) in items.enumerated() {
                if offset > 0 {
                    output += ","
                }
                appendCompact(item, to: &output)
            }
            output += "]"
        case .object(let object):
            output += "{"
            for (offset, entry) in object.entries.enumerated() {
                if offset > 0 {
                    output += ","
                }
                appendString(entry.key, to: &output)
                output += ":"
                appendCompact(entry.value, to: &output)
            }
            output += "}"
        default:
            append(value, indent: "", to: &output)
        }
    }

    private func append(_ value: JSONValue, indent: String, to output: inout String) {
        switch value {
        case .null:
            output += "null"
        case .bool(let flag):
            output += flag ? "true" : "false"
        case .number(let raw):
            output += raw
        case .string(let text):
            appendString(text, to: &output)
        case .array(let items):
            if items.isEmpty {
                output += format.expandedEmptyContainers ? "[\n\n\(indent)]" : "[]"
                return
            }
            let inner = indent + "  "
            output += "[\n"
            for (offset, item) in items.enumerated() {
                output += inner
                append(item, indent: inner, to: &output)
                output += offset == items.count - 1 ? "\n" : ",\n"
            }
            output += indent + "]"
        case .object(let object):
            if object.entries.isEmpty {
                output += format.expandedEmptyContainers ? "{\n\n\(indent)}" : "{}"
                return
            }
            let inner = indent + "  "
            output += "{\n"
            for (offset, entry) in object.entries.enumerated() {
                output += inner
                appendString(entry.key, to: &output)
                output += " : "
                append(entry.value, indent: inner, to: &output)
                output += offset == object.entries.count - 1 ? "\n" : ",\n"
            }
            output += indent + "}"
        }
    }

    private func appendString(_ text: String, to output: inout String) {
        output += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "/": output += format.escapesSlashes ? "\\/" : "/"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }
}

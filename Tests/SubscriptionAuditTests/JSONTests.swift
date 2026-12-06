import Foundation
import Testing
@testable import SubscriptionAudit

@Suite struct JSONTests {
    @Test func exampleStoreKitFileRoundTripsByteForByte() throws {
        let text = try String(contentsOf: Paths.storeKit, encoding: .utf8)
        let document = try JSONDocument(text: text)
        #expect(document.serialized() == text)
        #expect(document.format == JSONFormat(expandedEmptyContainers: false, escapesSlashes: true, trailingNewline: true))
    }

    @Test func olderXcodeStyleWithExpandedEmptyArraysRoundTrips() throws {
        let text = try String(contentsOf: Paths.fixtures.appendingPathComponent("Version3.storekit"), encoding: .utf8)
        let document = try JSONDocument(text: text)
        #expect(document.format.expandedEmptyContainers)
        #expect(document.serialized() == text)
    }

    @Test func slashesStayUnescapedWhenTheFileDoesNotEscapeThem() throws {
        let text = "{\n  \"url\" : \"https://example.com/a\"\n}"
        let document = try JSONDocument(text: text)
        #expect(!document.format.escapesSlashes)
        #expect(!document.format.trailingNewline)
        #expect(document.serialized() == text)
    }

    @Test func stringsKeepUnicodeAndEscapeControlCharacters() throws {
        let document = try JSONDocument(text: #"{"a":"Tüm \"Pro\"\n\t\u0001 \ud83c\udf3f"}"#)
        #expect(document.value["a"]?.stringValue == "Tüm \"Pro\"\n\t\u{01} 🌿")
        let written = JSONWriter(format: .xcode).write(document.value)
        #expect(written == "{\n  \"a\" : \"Tüm \\\"Pro\\\"\\n\\t\\u0001 🌿\"\n}\n")
    }

    @Test func numbersKeepTheirOriginalText() throws {
        let document = try JSONDocument(text: "[1, -0.50, 2e10, 0]")
        #expect(document.value == .array([.number("1"), .number("-0.50"), .number("2e10"), .number("0")]))
    }

    @Test(arguments: [
        ("{\"a\": 1,}", 1, 9, "expected a string key"),
        ("{\n  \"a\" : 1,\n  \"a\" : 2\n}", 3, 3, "the key \"a\" appears twice"),
        ("[1 2]", 1, 4, "expected ',' or ']'"),
        ("\"abc", 1, 5, "unterminated string"),
        ("01", 1, 2, "unexpected text after the JSON value"),
        ("[\"\\ud83c\"]", 1, 9, "unpaired surrogate")
    ])
    func parseErrorsNameTheLineAndColumn(input: String, line: Int, column: Int, reason: String) {
        #expect(throws: JSONParseError(line: line, column: column, reason: reason)) {
            try JSONDocument(text: input)
        }
    }

    @Test func deepNestingIsRejected() {
        let input = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
        #expect(throws: JSONParseError.self) {
            try JSONDocument(text: input)
        }
    }

    @Test func newKeysAreInsertedInSortedPosition() {
        var object = JSONObject(sorted: ["b": .null, "d": .null])
        object["c"] = .bool(true)
        object["a"] = .bool(false)
        object["e"] = .integer(5)
        #expect(object.keys == ["a", "b", "c", "d", "e"])
        object["c"] = nil
        #expect(object.keys == ["a", "b", "d", "e"])
    }

    @Test func compactOutputHasNoWhitespace() {
        let value = JSONValue.object(JSONObject(sorted: ["alg": .string("ES256"), "n": .array([.integer(1), .null])]))
        #expect(JSONWriter(format: .xcode).writeCompact(value) == #"{"alg":"ES256","n":[1,null]}"#)
    }
}

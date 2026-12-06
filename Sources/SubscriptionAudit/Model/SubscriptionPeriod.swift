import Foundation

public struct SubscriptionPeriod: Sendable, Hashable, Codable, CustomStringConvertible {
    public enum Unit: String, Sendable, Hashable, Codable, CaseIterable {
        case day = "D"
        case week = "W"
        case month = "M"
        case year = "Y"
    }

    public let value: Int
    public let unit: Unit

    public init(value: Int, unit: Unit) {
        switch unit {
        case .day where value % 7 == 0 && value > 0:
            self.value = value / 7
            self.unit = .week
        case .month where value % 12 == 0 && value > 0:
            self.value = value / 12
            self.unit = .year
        default:
            self.value = value
            self.unit = unit
        }
    }

    public init?(iso8601 text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard trimmed.hasPrefix("P"), trimmed.count >= 3, !trimmed.contains("T") else {
            return nil
        }
        let body = trimmed.dropFirst()
        guard let unitCharacter = body.last, let unit = Unit(rawValue: String(unitCharacter)),
              let value = Int(body.dropLast()), (1...9999).contains(value) else {
            return nil
        }
        self.init(value: value, unit: unit)
    }

    public init?(appStoreConnect name: String) {
        switch name {
        case "THREE_DAYS": self.init(value: 3, unit: .day)
        case "ONE_WEEK": self.init(value: 1, unit: .week)
        case "TWO_WEEKS": self.init(value: 2, unit: .week)
        case "ONE_MONTH": self.init(value: 1, unit: .month)
        case "TWO_MONTHS": self.init(value: 2, unit: .month)
        case "THREE_MONTHS": self.init(value: 3, unit: .month)
        case "SIX_MONTHS": self.init(value: 6, unit: .month)
        case "ONE_YEAR": self.init(value: 1, unit: .year)
        default: return nil
        }
    }

    public var iso8601: String {
        "P\(value)\(unit.rawValue)"
    }

    public var description: String {
        iso8601
    }

    public func multiplied(by count: Int) -> SubscriptionPeriod {
        SubscriptionPeriod(value: value * count, unit: unit)
    }

    public var approximateDays: Int {
        switch unit {
        case .day: value
        case .week: value * 7
        case .month: value * 30
        case .year: value * 365
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let period = SubscriptionPeriod(iso8601: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "\(text) is not an ISO 8601 period")
        }
        self = period
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso8601)
    }
}

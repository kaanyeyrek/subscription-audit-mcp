import Foundation

public enum ReportText {
    public static func render(_ report: AuditReport) -> String {
        var lines: [String] = ["Sources"]
        let width = report.sources.map(\.source.displayName.count).max() ?? 0
        for source in report.sources {
            lines.append("  " + pad(source.source.displayName, width) + "  " + source.label + ", " + source.detail)
            for note in source.notes {
                lines.append("  " + String(repeating: " ", count: width) + "  note: " + note)
            }
        }
        lines.append("Locales: " + (report.locales.isEmpty ? "not given, localization check skipped" : report.locales.joined(separator: ", ")))
        for finding in report.findings {
            lines.append("")
            lines.append(pad(finding.severity.rawValue, 7) + " " + finding.code.rawValue + "  " + finding.subject)
            let indent = String(repeating: " ", count: 8)
            lines.append(indent + finding.message)
            let valueWidth = finding.values.map(\.source.displayName.count).max() ?? 0
            for value in finding.values {
                lines.append(indent + pad(value.source.displayName, valueWidth) + "  " + value.value)
            }
            lines.append(indent + "fix: " + finding.suggestion)
        }
        lines.append("")
        var total = "\(report.errors) error\(report.errors == 1 ? "" : "s"), \(report.warnings) warning\(report.warnings == 1 ? "" : "s"), \(report.infos) info"
        if report.hiddenBelowSeverity > 0 {
            total += " (\(report.hiddenBelowSeverity) below the minimum severity not shown)"
        }
        lines.append(total)
        return lines.joined(separator: "\n")
    }

    public static func render(products catalog: Catalog) -> String {
        var lines = ["\(catalog.source.displayName): \(catalog.label), \(catalog.products.count) product\(catalog.products.count == 1 ? "" : "s")"]
        for note in catalog.notes {
            lines.append("note: " + note)
        }
        for product in catalog.products {
            var parts: [String] = []
            if let kind = product.kind {
                parts.append(kind.displayName)
            }
            if let period = product.period {
                parts.append(period.iso8601)
            }
            if let group = product.groupName {
                parts.append("group \(group)" + (product.groupLevel.map { " level \($0)" } ?? ""))
            }
            if let offer = product.introductoryOffer {
                parts.append(offer.description)
            }
            if let price = product.price {
                parts.append(price.description + (price.territory.map { " (\($0))" } ?? ""))
            }
            if let state = product.state {
                parts.append(state)
            }
            if !product.localizations.isEmpty {
                parts.append("locales " + product.localizations.map(\.locale).joined(separator: ", "))
            }
            if catalog.source == .revenueCat {
                parts.append(product.entitlements.isEmpty ? "no entitlement" : "entitlements " + product.entitlements.joined(separator: ", "))
            }
            lines.append("")
            lines.append(product.productID + (product.referenceName.map { "  \"\($0)\"" } ?? ""))
            lines.append("  " + parts.joined(separator: " · "))
        }
        if catalog.source == .revenueCat {
            for offering in catalog.offerings {
                lines.append("")
                lines.append("offering \(offering.lookupKey)" + (offering.isCurrent ? " (current)" : ""))
                for package in offering.packages {
                    lines.append("  \(package.lookupKey) -> " + (package.appStoreProductIDs.isEmpty ? "no App Store product" : package.appStoreProductIDs.joined(separator: ", ")))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }
}

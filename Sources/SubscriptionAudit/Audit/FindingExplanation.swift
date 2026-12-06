import Foundation

public struct FindingExplanation: Sendable, Hashable, Codable {
    public var code: FindingCode
    public var title: String
    public var severity: String
    public var whyItMatters: String
    public var howToFix: [String]

    public var text: String {
        var lines = ["\(code.rawValue): \(title)", "Severity: \(severity)", "", "Why it matters", whyItMatters, "", "How to fix"]
        lines += howToFix.map { "- \($0)" }
        return lines.joined(separator: "\n")
    }
}

extension FindingCode {
    public var explanation: FindingExplanation {
        switch self {
        case .missingInAppStoreConnect:
            FindingExplanation(
                code: self,
                title: "The product ID is not in App Store Connect",
                severity: "error",
                whyItMatters: "The app, the .storekit file or RevenueCat refers to a product that App Store Connect does not have. StoreKit returns no product for an unknown ID, so in TestFlight and in production the paywall row stays empty or the purchase button does nothing, while local tests with the .storekit file still pass. A typo in the ID has the same effect.",
                howToFix: [
                    "If the product should exist, create it in App Store Connect with exactly this product ID. Product IDs cannot be changed or reused after creation, so check the spelling first.",
                    "If the ID is a leftover, remove it from the .storekit file, the RevenueCat offerings and the app code.",
                    "If the product exists under a different ID, rename the reference in the app and in RevenueCat, not in App Store Connect."
                ]
            )
        case .missingInStoreKit:
            FindingExplanation(
                code: self,
                title: "The product is not in the StoreKit configuration file",
                severity: "warning, info when the product is removed from sale in App Store Connect",
                whyItMatters: "Xcode's StoreKit Testing only knows the products in the .storekit file. A product that App Store Connect sells but the file lacks cannot be bought in the simulator or in unit tests, so that path of the paywall is never exercised before release.",
                howToFix: [
                    "Run preview_storekit_fix to add it with the values from App Store Connect, review the diff, then apply_storekit_fix with the token.",
                    "Or let Xcode create a StoreKit configuration file that is synced with App Store Connect. A synced file replaces the hand-maintained one and cannot hold products that are not in App Store Connect."
                ]
            )
        case .missingInRevenueCat:
            FindingExplanation(
                code: self,
                title: "The product is not imported in RevenueCat, or is archived there",
                severity: "warning, info when the product is removed from sale in App Store Connect",
                whyItMatters: "RevenueCat maps a store product to entitlements through its own product record. A purchase of a product RevenueCat does not know may not unlock any entitlement, and the product cannot be put into an offering, so the paywall cannot show it.",
                howToFix: [
                    "In the RevenueCat dashboard, open the project, Product catalog > Products, and import or add the product for the App Store app.",
                    "Then attach it to the entitlement it should unlock and, if it is sold on a paywall, add it to a package in an offering.",
                    "If the finding says the product is archived in RevenueCat, unarchive it if it is still sold, or remove it from sale in App Store Connect if it is retired."
                ]
            )
        case .productWithoutEntitlement:
            FindingExplanation(
                code: self,
                title: "The product does not unlock any entitlement",
                severity: "warning",
                whyItMatters: "RevenueCat grants access through entitlements. A subscription or non-consumable that is attached to no active entitlement can be bought, and the customer is charged, but `customerInfo.entitlements` stays empty, so the app keeps the paywall up.",
                howToFix: [
                    "Attach the product to the entitlement it should unlock: Product catalog > Entitlements > the entitlement > Attach.",
                    "If the product is retired, archive it in RevenueCat and make sure no offering still sells it."
                ]
            )
        case .packageMissingProduct:
            FindingExplanation(
                code: self,
                title: "An offering package points to a product that is missing",
                severity: "error when the product is not in App Store Connect, warning when the package has no App Store product",
                whyItMatters: "The RevenueCat SDK drops packages whose store product cannot be fetched. If the package belongs to the current offering, the paywall loses a plan, or shows nothing when every package is affected. A package without an App Store product is empty on iOS.",
                howToFix: [
                    "Create the product in App Store Connect with the product ID the package uses, or point the package to the right product in RevenueCat.",
                    "For a package with no App Store product, attach the App Store product to the package, or remove the package if it is meant for another platform only."
                ]
            )
        case .typeMismatch:
            FindingExplanation(
                code: self,
                title: "The product type differs between sources",
                severity: "error",
                whyItMatters: "A product that is an auto-renewable subscription in App Store Connect but a non-consumable in the .storekit file, or a consumable in one place and a non-consumable in another, behaves differently at purchase time: consumables are never restored, non-consumables are never charged again, and only subscriptions renew. Tests against the wrong type pass while production behaves differently.",
                howToFix: [
                    "App Store Connect decides the type and it cannot be changed there. Change the .storekit file and the RevenueCat product to match it.",
                    "preview_storekit_fix changes the type between consumable and non-consumable. Moving a product between the subscription groups and the in-app purchase list has to be done in Xcode."
                ]
            )
        case .durationMismatch:
            FindingExplanation(
                code: self,
                title: "The subscription period differs between sources",
                severity: "error",
                whyItMatters: "The price text on a paywall usually comes from the period, as in \"$4.99 per month\". When the .storekit file says one year and App Store Connect says six months, the simulator shows a different promise than the App Store, and a paywall that computes savings between plans shows wrong numbers. RevenueCat uses the period for its charts and for some paywall templates.",
                howToFix: [
                    "App Store Connect is the reference: the period cannot be changed after the subscription is approved.",
                    "Update the .storekit file with preview_storekit_fix and apply_storekit_fix.",
                    "For RevenueCat, re-import the product or correct its duration in the product settings."
                ]
            )
        case .introOfferMismatch:
            FindingExplanation(
                code: self,
                title: "The introductory offer differs between sources",
                severity: "warning",
                whyItMatters: "One source has an introductory offer and the other has none, or the offer type, its number of periods or its price differs. The paywall then says \"Start free trial\" in the simulator and charges right away in production, or the other way round. Apple rejects apps whose paywall misstates the offer.",
                howToFix: [
                    "Decide which offer is intended and set it in App Store Connect for the territory you sell in.",
                    "Then update the .storekit file with preview_storekit_fix and apply_storekit_fix, so StoreKit Testing shows the same offer."
                ]
            )
        case .trialLengthMismatch:
            FindingExplanation(
                code: self,
                title: "The free trial length differs between sources",
                severity: "warning",
                whyItMatters: "The trial length is part of the purchase promise. A paywall that reads it from the .storekit file in tests and from App Store Connect in production can claim two weeks free while the customer is charged after one. RevenueCat paywalls and analytics use their own copy of the trial duration.",
                howToFix: [
                    "Keep App Store Connect as the reference and update the .storekit file with preview_storekit_fix and apply_storekit_fix.",
                    "In RevenueCat, re-import the product so the trial duration is read again."
                ]
            )
        case .priceMismatch:
            FindingExplanation(
                code: self,
                title: "The price differs between App Store Connect and the .storekit file",
                severity: "warning",
                whyItMatters: "Screenshots, snapshot tests and paywall copy that are checked against StoreKit Testing show a price customers never see. Savings badges such as \"Save 40%\" are computed from these prices and can be wrong in production.",
                howToFix: [
                    "Update the .storekit file with preview_storekit_fix and apply_storekit_fix. Only the territory that matches the file's storefront is compared and written.",
                    "If a price change is scheduled in App Store Connect, the comparison uses the price in effect today."
                ]
            )
        case .storefrontMismatch:
            FindingExplanation(
                code: self,
                title: "The audit territory is not the storefront of the .storekit file",
                severity: "info",
                whyItMatters: "A .storekit file holds one price per product, in the currency of its storefront, and App Store Connect sets introductory offers per territory. Comparing the file with App Store Connect values from another territory would report every product as different, so prices and introductory offers were not compared, and preview_storekit_fix leaves them as they are.",
                howToFix: [
                    "Run the audit with the territory that matches the file, or change the default storefront in Xcode's StoreKit editor and update the prices."
                ]
            )
        case .missingLocalization:
            FindingExplanation(
                code: self,
                title: "A shipped locale has no localization",
                severity: "warning, info when only the .storekit file is checked because no App Store Connect app is given",
                whyItMatters: "The App Store shows the product or subscription group name and description from the matching localization. Without one, customers in that language see another language on the purchase sheet and in subscription settings, and App Review can flag display names that do not match the app's language.",
                howToFix: [
                    "In App Store Connect, add the localization for the product (Localization section of the product page) or for the subscription group (App Store Localization on the group page).",
                    "A new localization goes through review with the next submission."
                ]
            )
        case .blockedState:
            FindingExplanation(
                code: self,
                title: "The product or group is in a state that stops it from being sold",
                severity: "error for Developer Action Needed and Rejected, warning for Missing Metadata, Waiting for Upload and removed from sale, info for Ready to Submit",
                whyItMatters: "Only approved products can be bought in production. Missing Metadata means a required field such as a localization, a price or the review screenshot is empty. Developer Action Needed and Rejected mean App Review sent it back. A product in Ready to Submit is complete but has to be submitted with an app version before anyone can buy it.",
                howToFix: [
                    "Open the product in App Store Connect and read the message at the top of the page; it names the missing field or the rejection reason.",
                    "For Missing Metadata, check the reference name, the price schedule, every localization, the availability and the review screenshot.",
                    "Submit the product with the next app version, or on its own once the app has an approved version."
                ]
            )
        case .duplicateReferenceName:
            FindingExplanation(
                code: self,
                title: "Two products share a reference name",
                severity: "warning",
                whyItMatters: "Reference names appear in App Store Connect, in sales reports and in Xcode's StoreKit editor. Two products with the same name are easy to mix up when editing prices or offers, and a copied entry with the old name often means one of them was never renamed after duplication.",
                howToFix: [
                    "Rename one of the products so each reference name says what is sold, such as \"Pro Monthly\" and \"Pro Weekly\".",
                    "In the .storekit file, the reference name is only a label; preview_storekit_fix sets it to the App Store Connect name for products that exist there."
                ]
            )
        }
    }
}

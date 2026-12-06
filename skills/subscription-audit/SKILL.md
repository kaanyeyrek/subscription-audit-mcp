---
name: subscription-audit
description: Check in-app purchase and subscription configuration with the subscription-audit MCP tools, which compare App Store Connect, the Xcode .storekit file and RevenueCat. Use it when the user asks whether products, prices, free trials, periods, entitlements, offerings or localizations agree, before a release that touches subscriptions, when a paywall shows the wrong price or trial, when a purchase does not unlock access, or when they name a finding code such as price_mismatch. The method is gather the sources, audit, explain, fix the local file after the user sees the diff, and give manual steps for the rest.
argument-hint: "[app id, .storekit file or RevenueCat project]"
---

# Subscription audit

The subscription-audit MCP server reads App Store Connect and RevenueCat with `GET` requests only and reads the `.storekit` file on this machine. App Store Connect is the reference: every suggestion moves the other sources toward it. Report values as the tools return them; do not guess prices, periods or states.

The project folder is `${CLAUDE_PROJECT_DIR}` unless the user names another one. Tools take absolute paths.

## 1. Gather the sources

Use every source the user has; the cross-source checks need two.

- App Store Connect: `app_id`, the numeric Apple ID under App Information, not the bundle ID. Ask for it if the user has not given it.
- StoreKit file: `storekit_path`. Look for `*.storekit` files under the project folder, leaving out `DerivedData`, `.build` and `Pods`. If there is more than one, ask which one the app's scheme uses.
- RevenueCat: `revenuecat_project_id`, such as `proj1a2b3c4d`, from the project's URL in the RevenueCat dashboard. Add `revenuecat_app_id` only when the project has more than one App Store app, or to compare a Mac App Store app.
- `locales`: the locales the app ships, such as `["en-US", "de-DE"]`. Without them the localization check is skipped, so ask, or read them from the `.lproj` folders and say that you did.
- `territory`: only when the user cares about prices in another storefront than the `.storekit` file's.

## 2. Audit

Call `audit` with those arguments. If the result says that keys are not set, do not ask the user to paste a key into the chat and do not open the `.p8` file. Tell them to run `/plugin configure subscription-audit@subscription-audit-mcp` and fill in the App Store Connect key ID, issuer ID and key file, or the RevenueCat key, or to set `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` and `REVENUECAT_API_KEY` in the environment Claude Code starts from. Then run `/mcp` and reconnect the server. Until then, audit the sources that need no key.

## 3. Report

Lead with the errors, then the warnings; mention the number of info findings and show them only if asked. For each finding give the subject, the value from each source side by side, and the fix the tool returned. Say which source has to change: the `.storekit` file and RevenueCat follow App Store Connect, never the other way round. Call `explain_finding` with the `code` when the user asks why one matters, and `list_products` with a `source` to show the raw values behind a finding.

## 4. Fix the .storekit file

For findings the `.storekit` file can fix, call `preview_storekit_fix` with `storekit_path`, `app_id` and, if used, `territory`. Show the diff as it came back and the list of changes, then ask. Call `apply_storekit_fix` with the `token` only after the user agrees to that diff. A token works once, for 30 minutes, and is refused when the file changed after the preview; preview again in that case. Run `audit` again afterwards and show what is left.

## 5. App Store Connect and RevenueCat

The tools never write to App Store Connect or RevenueCat. For findings that need a change there, give the steps in their web interfaces: the product, the field and the value from App Store Connect. A product in a state such as Missing Metadata or Developer Action Needed needs action in App Store Connect before it can be sold.

## Try it without keys

The plugin has made-up sample responses for an app called Fernly. With the plugin option "Use the sample data" turned on (`/plugin configure subscription-audit@subscription-audit-mcp`, then reconnect in `/mcp`), audit `app_id` 1234567890 and `revenuecat_project_id` proj1a2b3c4d. For the `.storekit` source, first copy `${CLAUDE_PLUGIN_ROOT}/Examples/Fernly.storekit` to a temporary folder and use the copy, so a fix never writes into the plugin.

## If the tools are missing

The plugin builds the server from source the first time it starts, which can take longer than the client waits. If no subscription-audit tools are available, run this once, with a timeout of ten minutes:

```sh
CLAUDE_PLUGIN_DATA="${CLAUDE_PLUGIN_DATA}" sh "${CLAUDE_PLUGIN_ROOT}/scripts/start-server.sh" --version
```

When it prints the version, ask the user to run `/mcp` and reconnect the subscription-audit server. If it fails, show the last lines of the build log it names. Building needs Swift 6.1 or later (Xcode 16.3 or later) on macOS 14 or later.

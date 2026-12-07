# subscription-audit-mcp

An MCP server and a command-line tool that catch subscription configuration drift before it reaches users. It compares in-app purchases and subscriptions in App Store Connect, the StoreKit configuration file you test with in Xcode, and RevenueCat, and reports every difference with a severity, the value from each source side by side, and a fix.

- `audit`: product IDs missing in a source, products that unlock no RevenueCat entitlement, offering packages that point to a missing product, type, period, introductory offer, free trial and price differences, missing localizations for the locales you ship, products and groups in a state that blocks sale, and duplicate reference names
- Five MCP tools with clear descriptions. Four of them only read, and App Store Connect and RevenueCat are only ever sent `GET` requests: there are no remote writes in 0.1
- The one write is local and takes two steps: `preview_storekit_fix` returns a unified diff and a token, and `apply_storekit_fix` writes exactly that diff to the `.storekit` file, and only with that token
- The same checks as a CLI, with JSON output and exit code 1 on errors for CI
- Installs as a Claude Code plugin with a skill and a key dialog, as an MCP bundle for Claude Desktop, or from source with a tested configuration for Codex CLI, Cursor, VS Code and Gemini CLI, including how each client passes the keys
- Swift 6 with strict concurrency, macOS 14 or later. The App Store Connect token is signed with CryptoKit. The server is built on the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk), the only dependency

## Motivation

A subscription product lives in three places in many apps:

- App Store Connect is what customers buy.
- The `.storekit` file is what the simulator, unit tests, snapshot tests and paywall previews sell.
- RevenueCat decides which entitlement a purchase unlocks and which products a paywall offers.

Each is edited by hand in its own interface, and nothing compares all three in one place. The drift is quiet:

- The yearly price changed in App Store Connect, the `.storekit` file still has the old one, and screenshots and the "Save 40%" badge are computed from the wrong number.
- The free trial went from two weeks to one in App Store Connect, and the paywall tested locally still promises two.
- A new product was never imported in RevenueCat, or was imported but not attached to an entitlement. The customer pays and the app keeps showing the paywall.
- A win-back offering points to a product ID that was never created, so the SDK drops the package.
- A tip was set up as a non-consumable in the `.storekit` file, so tests restore it.
- A subscription sits in Missing Metadata or Developer Action Needed, and nobody looks until release day.

subscription-audit reads all three, normalizes what each calls the same thing (`ONE_MONTH` in App Store Connect, `P1M` in the file and in RevenueCat, `en-US` and `en_US`), and lists the differences in one report. App Store Connect is the reference for everything it owns.

## When to use it

It is a good fit when:

- You test purchases with a hand-maintained `.storekit` file and sell through App Store Connect.
- You use RevenueCat and want to know that every App Store product is imported, attached to an entitlement and placed in the right packages.
- You want an AI agent to check this with a small, read-only tool set instead of a general API wrapper.
- You want the same check in CI before a release.

You probably do not need it when:

- Your StoreKit configuration file is synced with App Store Connect by Xcode and you do not use RevenueCat. Xcode then keeps the file in step for you.
- You use RevenueCat with its App Store Connect API key connected and only want to know whether each product exists in App Store Connect. RevenueCat's dashboard shows that as a store status per product. It does not compare periods or trials, does not flag products that unlock no entitlement, and does not look at the `.storekit` file.
- You want to create or change products, prices or offerings. This tool never writes to App Store Connect or RevenueCat. General App Store Connect MCP servers such as [asc-mcp](https://github.com/zelentsov-dev/asc-mcp) (about 500 tools) and [Heimdall](https://github.com/erayendes/app-store-connect-mcp) (about 800 tools, with a read-only mode and confirmation before writes) cover most of the API, and the [RevenueCat MCP server](https://www.revenuecat.com/docs/tools/mcp) can create and change apps, products and offerings. Use those to edit. subscription-audit-mcp does one job: compare, explain, and fix the local file.
- Your catalog is one non-consumable in one language. A look at App Store Connect is faster.

## Installation

| Way | For | Needs |
| --- | --- | --- |
| [Claude Code plugin](#claude-code-plugin) | Claude Code, with a skill that carries the method | Xcode 16.3 or later; the server is built from source on its first start |
| [MCP bundle](#mcp-bundle-for-claude-desktop) | Claude Desktop | nothing to build |
| [From source](#from-source) | Codex CLI, Cursor, VS Code, Gemini CLI and other MCP clients, and the command-line tool | Xcode 16.3 or later |

All three need macOS 14 or later.

### Claude Code plugin

```text
/plugin marketplace add kaanyeyrek/subscription-audit-mcp
/plugin install subscription-audit@subscription-audit-mcp
```

On Claude Code 2.1.275 or later, `/plugin install subscription-audit --marketplace kaanyeyrek/subscription-audit-mcp` does both in one step.

The plugin adds the server and a `subscription-audit` skill that tells the agent how to use it: gather every source you have, audit, explain the findings, preview the `.storekit` fix and apply it only after you have seen the diff, and give the steps for what has to change in App Store Connect or RevenueCat.

Claude Code asks for the keys when the plugin is enabled. `/plugin configure subscription-audit@subscription-audit-mcp` sets or changes them later. Every option can stay empty:

| Option | Becomes | Saved |
| --- | --- | --- |
| App Store Connect key ID | `ASC_KEY_ID` | `pluginConfigs` in Claude Code's `settings.json` |
| App Store Connect issuer ID | `ASC_ISSUER_ID` | `pluginConfigs` |
| App Store Connect key file | `ASC_KEY_PATH` | the path only, in `pluginConfigs`; the key stays in the `.p8` file |
| RevenueCat API key | `REVENUECAT_API_KEY` | the system's secure credential store, the Keychain on macOS |
| Use the sample data | `SUBSCRIPTION_AUDIT_REPLAY`, set to the plugin's `Examples/replay` | `pluginConfigs` |

An option left empty falls back to the variable of the same name in the environment Claude Code was started from, so keys you already export in your shell keep working; an option you fill in wins. `scripts/start-server.sh` does this mapping, and the tests check it. Run `/mcp` and reconnect the server after changing an option.

The first start builds the server, which takes a few minutes. Claude Code waits 30 seconds for a server, so in that first session `/mcp` shows it as failed while the build goes on in the background. When it is done, select the server in `/mcp` and choose Reconnect, or start the session with `MCP_TIMEOUT=600000 claude` to wait for it. The build is kept in the plugin's data folder and reused until the plugin is updated or a file in `Sources`, `Package.swift` or `Package.resolved` is newer than the build, as when you work on a clone with `claude --plugin-dir .`. To use a server you built yourself instead, set `SUBSCRIPTION_AUDIT_MCP_BIN` to its path before starting Claude Code.

### MCP bundle for Claude Desktop

Download `subscription-audit-mcp-0.1.0.mcpb` from the [release](https://github.com/kaanyeyrek/subscription-audit-mcp/releases/tag/0.1.0) and open it with Claude Desktop. The manifest declares the four key fields as optional settings and marks the RevenueCat key as sensitive, so Claude Desktop should ask for them and mask that key; the bundle has not been opened in Claude Desktop yet, so this is what the manifest asks for, not what was seen. The bundle holds one universal binary for Apple silicon and Intel; it is signed ad hoc and not notarized.

### From source

```sh
git clone https://github.com/kaanyeyrek/subscription-audit-mcp.git
cd subscription-audit-mcp
swift build -c release
mkdir -p ~/.local/bin
cp .build/release/subscription-audit .build/release/subscription-audit-mcp ~/.local/bin/
```

Requires Swift 6.1 or later (Xcode 16.3 or later). `subscription-audit-mcp` is the MCP server, `subscription-audit` the command-line tool. The library they share, `SubscriptionAudit`, is also a product of the package.

### Keys

The App Store Connect source needs a team API key, read from three environment variables:

```sh
export ASC_KEY_ID=XXXXXXXXXX
export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
export ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8
```

Create the key in App Store Connect under Users and Access, Integrations, App Store Connect API. Its role has to be able to see in-app purchases and subscriptions. Keep the `.p8` file outside your repositories. The tool reads it, signs a token valid for 19 minutes with ES256, and never prints the key or the token.

The RevenueCat source needs `REVENUECAT_API_KEY`, a secret key for API v2 (v1 keys do not work with v2). The tool reads apps, products, entitlements, offerings and packages, so read access to the project configuration is enough.

The `.storekit` source needs no key.

## Use it from an MCP client

Each client starts `subscription-audit-mcp` itself and passes environment variables its own way, and that decides where the keys go. The test suite starts the server from every snippet in this section with the variable names it shows and made-up values, and checks that the App Store Connect variables reach the server.

### Claude Code

```sh
claude mcp add subscription-audit \
  -e ASC_KEY_ID=XXXXXXXXXX \
  -e ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
  -e ASC_KEY_PATH=$HOME/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8 \
  -e REVENUECAT_API_KEY=sk_xxxxxxxxxxxxxxxx \
  -- $HOME/.local/bin/subscription-audit-mcp
```

Leave out `REVENUECAT_API_KEY` if you do not use RevenueCat. Claude Code also passes its own environment to the server, so variables you export in your shell need no `-e`. Then ask, for example:

> Audit app 1234567890 against Config/Products.storekit and RevenueCat project proj1a2b3c4d. We ship en-US, de-DE and tr.

The agent calls `audit`, can call `explain_finding` for a code you ask about, and for the `.storekit` findings calls `preview_storekit_fix`, shows you the diff and applies it only after you agree.

### Claude Desktop

In `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "subscription-audit": {
      "command": "/Users/you/.local/bin/subscription-audit-mcp",
      "env": {
        "ASC_KEY_ID": "XXXXXXXXXX",
        "ASC_ISSUER_ID": "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
        "ASC_KEY_PATH": "/Users/you/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8",
        "REVENUECAT_API_KEY": "sk_xxxxxxxxxxxxxxxx"
      }
    }
  }
}
```

Claude Desktop does not read the variables exported in your shell, so the values go in the file, as plain text. For App Store Connect that is only the key's path and IDs; the key stays in the `.p8` file. The RevenueCat key itself is stored there, which is one more reason to give it read access only. The [MCP bundle](#mcp-bundle-for-claude-desktop) marks it as sensitive in its manifest instead.

### Codex CLI

```sh
codex mcp add subscription-audit \
  --env ASC_KEY_ID=XXXXXXXXXX \
  --env ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
  --env ASC_KEY_PATH=$HOME/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8 \
  --env REVENUECAT_API_KEY=sk_xxxxxxxxxxxxxxxx \
  -- $HOME/.local/bin/subscription-audit-mcp
```

Codex passes only a short list of variables, such as `HOME` and `PATH`, to MCP servers, so without `env` or `env_vars` the server sees no keys even when your shell has them. `env_vars` in `~/.codex/config.toml` forwards the named variables from the environment Codex starts in, which keeps the RevenueCat key out of the file:

```toml
[mcp_servers.subscription-audit]
command = "/Users/you/.local/bin/subscription-audit-mcp"
env_vars = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH", "REVENUECAT_API_KEY"]
```

### Cursor

In `~/.cursor/mcp.json`, or `.cursor/mcp.json` in a project:

```json
{
  "mcpServers": {
    "subscription-audit": {
      "command": "/Users/you/.local/bin/subscription-audit-mcp",
      "env": {
        "ASC_KEY_ID": "XXXXXXXXXX",
        "ASC_ISSUER_ID": "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
        "ASC_KEY_PATH": "/Users/you/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8",
        "REVENUECAT_API_KEY": "sk_xxxxxxxxxxxxxxxx"
      }
    }
  }
}
```

### VS Code

In `.vscode/mcp.json`:

```json
{
  "inputs": [
    {
      "type": "promptString",
      "id": "revenuecat-api-key",
      "description": "RevenueCat API v2 secret key",
      "password": true
    }
  ],
  "servers": {
    "subscription-audit": {
      "type": "stdio",
      "command": "/Users/you/.local/bin/subscription-audit-mcp",
      "env": {
        "ASC_KEY_ID": "XXXXXXXXXX",
        "ASC_ISSUER_ID": "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
        "ASC_KEY_PATH": "/Users/you/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8",
        "REVENUECAT_API_KEY": "${input:revenuecat-api-key}"
      }
    }
  }
}
```

VS Code asks for the RevenueCat key the first time the server starts and stores it securely, so the file holds no secret and can be shared with the project.

### Gemini CLI

```sh
gemini mcp add --scope user \
  -e 'ASC_KEY_ID=$ASC_KEY_ID' \
  -e 'ASC_ISSUER_ID=$ASC_ISSUER_ID' \
  -e 'ASC_KEY_PATH=$ASC_KEY_PATH' \
  -e 'REVENUECAT_API_KEY=$REVENUECAT_API_KEY' \
  subscription-audit $HOME/.local/bin/subscription-audit-mcp
```

Or the same entry in `~/.gemini/settings.json`:

```json
{
  "mcpServers": {
    "subscription-audit": {
      "command": "/Users/you/.local/bin/subscription-audit-mcp",
      "env": {
        "ASC_KEY_ID": "$ASC_KEY_ID",
        "ASC_ISSUER_ID": "$ASC_ISSUER_ID",
        "ASC_KEY_PATH": "$ASC_KEY_PATH",
        "REVENUECAT_API_KEY": "$REVENUECAT_API_KEY"
      }
    }
  }
}
```

Gemini CLI removes variables whose names contain `KEY`, `TOKEN`, `SECRET` and similar words from the environment it passes to MCP servers, which takes out `ASC_KEY_ID`, `ASC_KEY_PATH` and `REVENUECAT_API_KEY` unless `env` names them. The single quotes keep `$ASC_KEY_ID` from being expanded when the entry is written; Gemini reads the value from its own environment when it starts the server, so the keys stay out of `settings.json`.

### Other clients

Most other clients take the Claude Desktop entry above. Check whether yours passes its own environment to servers; if it does not, or if it filters names that contain `KEY`, set the four variables in its `env`.

### Try it without keys

The repository has sample responses for a made-up app, written from the App Store Connect and RevenueCat API documentation (see [Demo](#demo)). With `SUBSCRIPTION_AUDIT_REPLAY` set, the server answers every request from them and needs no keys:

```sh
claude mcp add subscription-audit-demo \
  -e SUBSCRIPTION_AUDIT_REPLAY=$PWD/Examples/replay \
  -- $PWD/.build/release/subscription-audit-mcp
```

Run the command in the clone, then ask for an audit of app 1234567890 with `Examples/Fernly.storekit` (give its absolute path) and RevenueCat project proj1a2b3c4d. In the plugin, turn on "Use the sample data" instead, and point the agent to a copy of the plugin's `Examples/Fernly.storekit`, so a fix does not write into the plugin.

## Tools

| Tool | Reads | Writes | Returns |
| --- | --- | --- | --- |
| `audit` | App Store Connect, the `.storekit` file, RevenueCat: whichever you name | nothing | findings with code, severity, subject, the value from each source and a fix |
| `list_products` | one source | nothing | products as the tool reads them, with RevenueCat entitlements and offerings |
| `explain_finding` | nothing | nothing | why a finding code matters and how to fix it |
| `preview_storekit_fix` | App Store Connect and the `.storekit` file | nothing | a unified diff, the list of changes and a token |
| `apply_storekit_fix` | the `.storekit` file | the `.storekit` file | the changes it wrote |

Each successful result has a text block for the model and `structuredContent` with the same data as JSON. A failed call returns a text block with `isError`. The first four tools are annotated `readOnlyHint`; `apply_storekit_fix` is annotated `destructiveHint`, because it overwrites values in the file.

`preview_storekit_fix` makes the file match App Store Connect: reference names, family sharing, subscription periods, group levels, product and group localizations, prices and introductory offers when the territory is the file's storefront, and products that are missing from the file. A product that exists only in the file is left alone and listed as not changed. A file that is read-only is not written.

## Demo

[`Examples`](Examples) has a made-up plant care app, Fernly: sample App Store Connect and RevenueCat responses in [`Examples/replay`](Examples/replay), written by hand from the API documentation rather than recorded from a live account, and a StoreKit file, [`Examples/Fernly.storekit`](Examples/Fernly.storekit), that has drifted from them. `--replay` answers every request from these files, so the commands below run without keys. A request with no saved response fails instead of reaching the network.

The tests run the commands in this section and check that the output below is current.

```text
$ subscription-audit audit --app-id 1234567890 --storekit Examples/Fernly.storekit --revenuecat-project proj1a2b3c4d --locales en-US,de-DE,tr --replay Examples/replay --min-severity error
Sources
  App Store Connect  app 1234567890, 5 products, 1 subscription group, prices in USA
  .storekit          Fernly.storekit, 5 products, storefront USA
  RevenueCat         project proj1a2b3c4d, 5 products, 1 entitlement, 2 offerings
                     note: 1 product of other stores or apps left out
Locales: en-US, de-DE, tr

error   missing_in_app_store_connect  com.example.fernly.pro.monthly.2023
        In RevenueCat but not in App Store Connect (app 1234567890).
        App Store Connect  missing
        .storekit          missing
        RevenueCat         present
        fix: Create it in App Store Connect with exactly this product ID, or remove it from RevenueCat if it is a leftover.

error   missing_in_app_store_connect  com.example.fernly.pro.weekly
        In Fernly.storekit but not in App Store Connect (app 1234567890).
        App Store Connect  missing
        .storekit          present
        RevenueCat         missing
        fix: Create it in App Store Connect with exactly this product ID, or remove it from Fernly.storekit if it is a leftover.

error   package_missing_product  offering winback package $rc_monthly com.example.fernly.pro.monthly.2023
        The package points to a product that App Store Connect does not have; the SDK drops it.
        RevenueCat         com.example.fernly.pro.monthly.2023
        App Store Connect  missing
        fix: Create com.example.fernly.pro.monthly.2023 in App Store Connect, or attach an existing product to the package.

error   type_mismatch  com.example.fernly.tip.small
        The product type differs.
        App Store Connect  consumable
        .storekit          non-consumable
        fix: App Store Connect decides the type: make it a consumable in Fernly.storekit.

error   duration_mismatch  com.example.fernly.pro.quarterly
        The subscription period differs.
        App Store Connect  P3M
        RevenueCat         P6M
        fix: App Store Connect has P3M. Set the same period in RevenueCat.

error   duration_mismatch  com.example.fernly.pro.yearly
        The subscription period differs.
        App Store Connect  P1Y
        .storekit          P6M
        RevenueCat         P1Y
        fix: App Store Connect has P1Y. Set the same period in Fernly.storekit.

error   blocked_state  com.example.fernly.tip.small
        Developer Action Needed: App Review sent it back with a request.
        App Store Connect  DEVELOPER_ACTION_NEEDED
        fix: Open it in App Store Connect; the message at the top of the page names what is missing or why it was returned.

7 errors, 0 warnings, 0 info (13 below the minimum severity not shown)
```

Without `--min-severity error`, the same run also lists 13 warnings: the quarterly plan missing from the `.storekit` file, the tip missing from RevenueCat, two products that unlock no entitlement, a package with only a Google Play product, the monthly plan's free trial that App Store Connect does not have, the yearly plan's trial (`P1W` in App Store Connect and RevenueCat, `P2W` in the file) and price (39.99 against 34.99), three missing localizations, the quarterly plan in Missing Metadata, and two products in the file named "Pro Monthly".

`fix-storekit` shows what `preview_storekit_fix` would write. It writes nothing without `--apply` and the token:

<details>
<summary>Diff and summary</summary>

```text
$ subscription-audit fix-storekit --storekit Examples/Fernly.storekit --app-id 1234567890 --replay Examples/replay
--- a/Fernly.storekit
+++ b/Fernly.storekit
@@ -18,9 +18,19 @@
       "internalID" : "6740000011",
       "localizations" : [
         {
-          "description" : "All Pro features, one payment.",
+          "description" : "Every Pro feature, paid once.",
           "displayName" : "Fernly Lifetime",
           "locale" : "en_US"
+        },
+        {
+          "description" : "Alle Pro-Funktionen, einmal bezahlt.",
+          "displayName" : "Fernly für immer",
+          "locale" : "de_DE"
+        },
+        {
+          "description" : "Tüm Pro özellikleri, tek ödeme.",
+          "displayName" : "Fernly Ömür Boyu",
+          "locale" : "tr"
         }
       ],
       "productID" : "com.example.fernly.lifetime",
@@ -36,11 +46,21 @@
           "description" : "Say thanks with a small tip.",
           "displayName" : "Small Tip",
           "locale" : "en_US"
+        },
+        {
+          "description" : "Sag danke mit einem kleinen Trinkgeld.",
+          "displayName" : "Kleines Trinkgeld",
+          "locale" : "de_DE"
+        },
+        {
+          "description" : "Küçük bir bahşişle teşekkür et.",
+          "displayName" : "Küçük Bahşiş",
+          "locale" : "tr"
         }
       ],
       "productID" : "com.example.fernly.tip.small",
       "referenceName" : "Small Tip",
-      "type" : "NonConsumable"
+      "type" : "Consumable"
     }
   ],
   "settings" : {
@@ -57,6 +77,10 @@
         {
           "displayName" : "Fernly Pro",
           "locale" : "en_US"
+        },
+        {
+          "displayName" : "Fernly Pro",
+          "locale" : "de_DE"
         }
       ],
       "name" : "Fernly Pro",
@@ -68,11 +92,7 @@
           "familyShareable" : true,
           "groupNumber" : 2,
           "internalID" : "6740000001",
-          "introductoryOffer" : {
-            "internalID" : "B7E2D901",
-            "paymentMode" : "free",
-            "subscriptionPeriod" : "P3D"
-          },
+          "introductoryOffer" : null,
           "localizations" : [
             {
               "description" : "Every Pro feature, billed monthly.",
@@ -95,24 +115,34 @@
         {
           "adHocOffers" : [],
           "codeOffers" : [],
-          "displayPrice" : "34.99",
+          "displayPrice" : "39.99",
           "familyShareable" : true,
           "groupNumber" : 1,
           "internalID" : "6740000002",
           "introductoryOffer" : {
             "internalID" : "C4A81F02",
             "paymentMode" : "free",
-            "subscriptionPeriod" : "P2W"
+            "subscriptionPeriod" : "P1W"
           },
           "localizations" : [
             {
               "description" : "Every Pro feature, billed yearly.",
               "displayName" : "Fernly Pro",
               "locale" : "en_US"
+            },
+            {
+              "description" : "Alle Pro-Funktionen, jährlich abgerechnet.",
+              "displayName" : "Fernly Pro",
+              "locale" : "de_DE"
+            },
+            {
+              "description" : "Tüm Pro özellikleri, yıllık ödeme.",
+              "displayName" : "Fernly Pro",
+              "locale" : "tr"
             }
           ],
           "productID" : "com.example.fernly.pro.yearly",
-          "recurringSubscriptionPeriod" : "P6M",
+          "recurringSubscriptionPeriod" : "P1Y",
           "referenceName" : "Pro Yearly",
           "subscriptionGroupID" : "A1B2C3D4",
           "type" : "RecurringSubscription",
@@ -136,6 +166,28 @@
           "productID" : "com.example.fernly.pro.weekly",
           "recurringSubscriptionPeriod" : "P1W",
           "referenceName" : "Pro Monthly",
+          "subscriptionGroupID" : "A1B2C3D4",
+          "type" : "RecurringSubscription",
+          "winbackOffers" : []
+        },
+        {
+          "adHocOffers" : [],
+          "codeOffers" : [],
+          "displayPrice" : "0",
+          "familyShareable" : false,
+          "groupNumber" : 3,
+          "internalID" : "6740000003",
+          "introductoryOffer" : null,
+          "localizations" : [
+            {
+              "description" : "Every Pro feature, billed every three months.",
+              "displayName" : "Fernly Pro",
+              "locale" : "en_US"
+            }
+          ],
+          "productID" : "com.example.fernly.pro.quarterly",
+          "recurringSubscriptionPeriod" : "P3M",
+          "referenceName" : "Pro Quarterly",
           "subscriptionGroupID" : "A1B2C3D4",
           "type" : "RecurringSubscription",
           "winbackOffers" : []
14 changes to Examples/Fernly.storekit:
- com.example.fernly.lifetime: de-DE localization added
- com.example.fernly.lifetime: en-US description updated
- com.example.fernly.lifetime: tr localization added
- com.example.fernly.pro.monthly: introductoryOffer free trial P3D -> none
- com.example.fernly.pro.quarterly: added to group Fernly Pro; no App Store Connect price for USA, set displayPrice in Xcode
- com.example.fernly.pro.yearly: displayPrice 34.99 -> 39.99
- com.example.fernly.pro.yearly: de-DE localization added
- com.example.fernly.pro.yearly: tr localization added
- com.example.fernly.pro.yearly: recurringSubscriptionPeriod "P6M" -> "P1Y"
- com.example.fernly.pro.yearly: introductoryOffer free trial P2W -> free trial P1W
- com.example.fernly.tip.small: de-DE localization added
- com.example.fernly.tip.small: tr localization added
- com.example.fernly.tip.small: type "NonConsumable" -> "Consumable"
- group Fernly Pro: de-DE localization added
Not changed:
- com.example.fernly.pro.weekly: not in App Store Connect, left as it is

To write this change: subscription-audit fix-storekit --storekit Examples/Fernly.storekit --app-id 1234567890 --replay Examples/replay --apply c7f0f68e72d7ea29c684
```

</details>

The quarterly plan has no price in App Store Connect yet (it is in Missing Metadata), so it is added with `"displayPrice" : "0"` and the summary says so.

## Usage

### audit

```sh
subscription-audit audit --app-id 1234567890 --storekit Config/Products.storekit --locales en-US,de-DE
subscription-audit audit --app-id 1234567890 --revenuecat-project proj1a2b3c4d --min-severity warning
subscription-audit audit --storekit Config/Products.storekit --revenuecat-project proj1a2b3c4d --json
```

Give any combination of sources; the cross-source checks need two. Prices and introductory offers are read for one territory: `--territory`, otherwise the `.storekit` file's storefront, otherwise USA. Without `--locales` the localization check is skipped. The exit code is 0 when there is no error finding, 1 when there is one, and 2 when the audit could not run, so it can guard a release branch in CI:

```yaml
- name: Check subscription configuration
  env:
    ASC_KEY_ID: ${{ secrets.ASC_KEY_ID }}
    ASC_ISSUER_ID: ${{ secrets.ASC_ISSUER_ID }}
    ASC_KEY_P8: ${{ secrets.ASC_KEY_P8 }}
  run: |
    export ASC_KEY_PATH="$RUNNER_TEMP/AuthKey.p8"
    printf '%s' "$ASC_KEY_P8" > "$ASC_KEY_PATH"
    subscription-audit audit --app-id 1234567890 --storekit Config/Products.storekit
```

### products

```sh
subscription-audit products --source app-store-connect --app-id 1234567890
subscription-audit products --source storekit --storekit Config/Products.storekit
subscription-audit products --source revenuecat --revenuecat-project proj1a2b3c4d --json
```

### explain

```sh
subscription-audit explain
subscription-audit explain trial_length_mismatch
```

### fix-storekit

```sh
subscription-audit fix-storekit --storekit Config/Products.storekit --app-id 1234567890
subscription-audit fix-storekit --storekit Config/Products.storekit --app-id 1234567890 --apply TOKEN
```

The first command prints the diff, the change list and the token. The second one, with that token, works out the change again and writes it only when it is still the same change, which is the case when neither the file nor App Store Connect changed in between.

## Findings

| Code | Severity | Compares |
| --- | --- | --- |
| `missing_in_app_store_connect` | error | product IDs in the file or RevenueCat that App Store Connect does not have |
| `missing_in_storekit` | warning, info when removed from sale | App Store Connect or RevenueCat products the file lacks |
| `missing_in_revenuecat` | warning, info when removed from sale | products not imported for the RevenueCat App Store app, or archived there |
| `product_without_entitlement` | warning | RevenueCat products, other than consumables, that no active entitlement includes |
| `package_missing_product` | error or warning | packages of active offerings whose App Store product is missing, or that have none |
| `type_mismatch` | error | consumable, non-consumable, non-renewing or auto-renewable |
| `duration_mismatch` | error | subscription period in all three sources |
| `intro_offer_mismatch` | warning | introductory offer presence, type, periods and price, App Store Connect against the file |
| `trial_length_mismatch` | warning | free trial length, App Store Connect against the file both ways; RevenueCat only when it has a trial |
| `price_mismatch` | warning | price in the territory, App Store Connect against the file |
| `storefront_mismatch` | info | the territory is not the file's storefront, so prices and introductory offers were not compared |
| `missing_localization` | warning, info when only the `.storekit` file is checked | product and subscription group localizations against `--locales` |
| `blocked_state` | error, warning or info | review states that stop a sale, from Developer Action Needed to Ready to Submit |
| `duplicate_reference_name` | warning | reference names used twice within one source |

`subscription-audit explain` and the `explain_finding` tool give the reason and the fix for each.

## Design notes

**App Store Connect is the reference.** Customers buy what App Store Connect sells, so every suggestion moves the other sources toward it, and the fix tool only ever changes the local file.

**Values are normalized before they are compared.** Periods become ISO 8601 durations, so `P7D` equals `P1W` and `P12M` equals `P1Y`. Locales compare without regard to `-` or `_`. Prices compare as decimals, so `4.990` equals `4.99`. A free trial compares by its total length.

**Prices and offers are compared in one territory.** A `.storekit` file holds one price per product, in its storefront's currency, and App Store Connect sets introductory offers per territory. When the audit territory is not the file's storefront, the tool says so instead of reporting every price and offer, and the fix leaves both alone. For App Store Connect it takes the price in effect today, so a scheduled price change does not count, and it ignores prices and offers for monthly-billed plans.

**Remote access is read-only by construction.** The transport has no method parameter and sets `GET` itself. The App Store Connect client refuses a pagination link that is not `https` or points to another host, so the token only goes to `https://api.appstoreconnect.apple.com`; the RevenueCat client does the same for `https://api.revenuecat.com`.

**The file keeps Xcode's format.** The `.storekit` file is parsed into an ordered tree, changed, and written back the way Xcode writes it: sorted keys, `" : "`, two-space indentation, escaped slashes, and empty arrays in the style the file already uses. The diff shows only real changes; the tests check that the example file (format version 4) and a version 3 file round-trip byte for byte. Both versions use the same keys for subscriptions (`groupNumber`, `subscriptionGroupID`); only version 4 files get `winbackOffers` on added subscriptions. Older format versions have not been tested. A `.storekit` path that is a symbolic link is written through the link, so the link stays and its target changes. The diff uses Myers' algorithm in linear space: memory grows with the size of the file, and time with the size times the number of changed lines. An introductory offer whose `numberOfPeriods` is not between 1 and 120 makes the file unreadable with a clear error, instead of being guessed at.

**A write needs a token from a preview.** The server gives every preview its own random token and keeps the previewed path and text with it. It writes exactly that text to that path, refuses when the file changed after the preview, and accepts each token once, for 30 minutes. The command line keeps no state: its token is a hash of the file name, the file's content at preview time and the new content, and `--apply` works the change out again for the file named in the same command and writes only when the tokens match.

**Errors are meant for the model.** A bad argument, a missing key or an HTTP error comes back as a tool result with `isError`, phrased so the agent can fix the call. An unknown tool is a JSON-RPC error (-32602), as is an unknown method (-32601). The server negotiates MCP protocol versions 2024-11-05 through 2025-11-25 through the SDK. Two malformed requests get the SDK's codes rather than the ones the JSON-RPC spec suggests: a `tools/call` without `params`, without `name` or with `arguments` that is not an object gets -32603 instead of -32602, and a message whose `jsonrpc` is not `"2.0"` gets -32700. A line that is not valid JSON gets -32700 with a generated string as its `id` instead of `null`. The server runs the SDK in its default, non-strict mode, because strict mode in 0.12.1 drops a request sent before `initialize` without any reply; as a result a `tools/list` sent before `initialize` is answered with the tool list. None of this affects a client that follows the protocol.

**Tests do not touch the network.** Unit tests serve the sample responses and record every request, so "the keys only go to the two API hosts over `https`" and "the token is signed and valid" are assertions. "Only `GET`" is not a test: it holds by construction, as above. The end-to-end tests start the real server, talk JSON-RPC to it over stdin and stdout, initialize, list the tools and call each one on the sample responses, and run the command line the same way. Their processes get an environment without keys.

## Not included

- Live verification beyond in-app purchases. Only the App Store Connect in-app purchase endpoints have been checked against a real app. The subscription endpoints (groups, subscriptions, prices, introductory offers) have only returned empty lists in a real run, and the RevenueCat source has not run against the live API. Both are tested on the sample responses, which were written from the same API documentation as the parser, so a field the documentation names wrongly would not be caught.
- Writes to App Store Connect or RevenueCat. 0.1 reads them only.
- Promotional offers, offer codes and win-back offers. Only introductory offers are compared.
- A free trial that App Store Connect has and RevenueCat lacks. RevenueCat's trial length is compared only when RevenueCat has a trial.
- Monthly-billed plans for annual subscriptions: their prices and offers are ignored.
- Individual API keys. Only team keys with an issuer ID.
- Google Play and the other stores RevenueCat supports. Their products are left out of the comparison. A Mac App Store app in RevenueCat is compared only when you name it with `--revenuecat-app` (`revenuecat_app_id` in the tools), because its products usually belong to another App Store Connect app.
- Subscription group membership: a subscription in another group in the file than in App Store Connect is not reported, and the fix does not move it.
- Moving a product between the in-app purchase list and a subscription group in the file, or removing products from it.
- Family sharing differences are fixed in the file but not reported as findings.
- Prices and introductory offers in more than one territory per run, availability, and review screenshots.
- Linux and Windows. Signing uses CryptoKit.
- A notarized binary. The one in the MCP bundle is signed ad hoc.
- A remote (HTTP) server. The server reads local files and your keys, so it runs only over standard input and output on your machine.

## Development

```sh
swift build
swift test
```

The files that package the server for clients:

| File | What it is |
| --- | --- |
| `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` | the Claude Code plugin and the marketplace that lists it, with the key options |
| `.mcp.json`, `scripts/start-server.sh` | how the plugin starts the server: maps the options to the key variables, builds on first start, then reuses the build until a source file changes |
| `skills/subscription-audit/SKILL.md` | the skill the plugin adds |
| `mcpb/manifest.json`, `scripts/build-mcpb.sh` | the Claude Desktop bundle; the script builds it for both architectures and prints its SHA-256 |
| `server.json` | the entry for the official MCP Registry |
| `glama.json` | the maintainer of the Glama listing |

`ClientConfigTests` checks these files against the server and the README. `claude plugin validate .` checks the plugin. To try the plugin from a clone, run `claude --plugin-dir .`; a plain `claude` in the clone offers `.mcp.json` as a project server, which you can decline, because that file is for the plugin.

## License

MIT. See [LICENSE](LICENSE).

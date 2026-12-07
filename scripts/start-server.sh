#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)

if [ -n "${SUBSCRIPTION_AUDIT_PLUGIN_ASC_KEY_ID:-}" ]; then export ASC_KEY_ID="$SUBSCRIPTION_AUDIT_PLUGIN_ASC_KEY_ID"; fi
if [ -n "${SUBSCRIPTION_AUDIT_PLUGIN_ASC_ISSUER_ID:-}" ]; then export ASC_ISSUER_ID="$SUBSCRIPTION_AUDIT_PLUGIN_ASC_ISSUER_ID"; fi
if [ -n "${SUBSCRIPTION_AUDIT_PLUGIN_ASC_KEY_PATH:-}" ]; then export ASC_KEY_PATH="$SUBSCRIPTION_AUDIT_PLUGIN_ASC_KEY_PATH"; fi
if [ -n "${SUBSCRIPTION_AUDIT_PLUGIN_REVENUECAT_API_KEY:-}" ]; then export REVENUECAT_API_KEY="$SUBSCRIPTION_AUDIT_PLUGIN_REVENUECAT_API_KEY"; fi
if [ "${SUBSCRIPTION_AUDIT_PLUGIN_SAMPLE_DATA:-}" = "true" ]; then export SUBSCRIPTION_AUDIT_REPLAY="$root/Examples/replay"; fi
unset SUBSCRIPTION_AUDIT_PLUGIN_ASC_KEY_ID SUBSCRIPTION_AUDIT_PLUGIN_ASC_ISSUER_ID SUBSCRIPTION_AUDIT_PLUGIN_ASC_KEY_PATH SUBSCRIPTION_AUDIT_PLUGIN_REVENUECAT_API_KEY SUBSCRIPTION_AUDIT_PLUGIN_SAMPLE_DATA

if [ -n "${SUBSCRIPTION_AUDIT_MCP_BIN:-}" ]; then
    exec "$SUBSCRIPTION_AUDIT_MCP_BIN" "$@"
fi

if [ -n "${CLAUDE_PLUGIN_DATA:-}" ]; then
    scratch="$CLAUDE_PLUGIN_DATA/build"
else
    scratch="$root/.build"
fi
binary="$scratch/release/subscription-audit-mcp"
stamp="$scratch/subscription-audit-mcp.source"
log="$scratch/subscription-audit-mcp-build.log"

if [ -x "$binary" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$root" ] \
    && [ -z "$(find "$root/Package.swift" "$root/Package.resolved" "$root/Sources" -newer "$stamp" -print 2>/dev/null | head -n 1)" ]; then
    exec "$binary" "$@"
fi

if ! command -v swift >/dev/null 2>&1; then
    echo "subscription-audit-mcp: building the server needs Swift 6.1 or later (Xcode 16.3 or later), or set SUBSCRIPTION_AUDIT_MCP_BIN to a built subscription-audit-mcp." >&2
    exit 1
fi

mkdir -p "$scratch"
echo "subscription-audit-mcp: building the server in $scratch. The first build takes a few minutes; the log is $log." >&2
nohup swift build -c release --product subscription-audit-mcp --package-path "$root" --scratch-path "$scratch" >>"$log" 2>&1 </dev/null &
if ! wait $!; then
    tail -n 20 "$log" >&2
    echo "subscription-audit-mcp: the build failed. The full log is $log." >&2
    exit 1
fi
printf '%s\n' "$root" >"$stamp"
exec "$binary" "$@"

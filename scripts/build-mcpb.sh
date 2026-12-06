#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
name=subscription-audit-mcp
version=$(plutil -extract version raw -o - "$root/mcpb/manifest.json")
dist="$root/dist"
stage="$dist/$name"
bundle="$dist/$name-$version.mcpb"
archs=${MCPB_ARCHS:-arm64 x86_64}

rm -rf "$stage" "$bundle"
mkdir -p "$stage/server"
slices=""
for arch in $archs; do
    scratch="$root/.build/mcpb-$arch"
    swift build -c release --product "$name" --arch "$arch" --package-path "$root" --scratch-path "$scratch" >&2
    slices="$slices $(swift build -c release --product "$name" --arch "$arch" --package-path "$root" --scratch-path "$scratch" --show-bin-path)/$name"
done
lipo -create -output "$stage/server/$name" $slices
built=$("$stage/server/$name" --version)
if [ "$built" != "$name $version" ]; then
    echo "The binary reports \"$built\", but mcpb/manifest.json says $version." >&2
    exit 1
fi
cp "$root/mcpb/manifest.json" "$stage/manifest.json"
cp "$root/LICENSE" "$stage/LICENSE"
(cd "$stage" && zip -q -X -r "$bundle" manifest.json LICENSE server)
sha=$(shasum -a 256 "$bundle" | cut -d ' ' -f 1)

if [ "${1:-}" = "--update-server-json" ]; then
    sed -i '' -E "s|(\"fileSha256\": \")[0-9a-f]{64}|\1$sha|" "$root/server.json"
fi

echo "bundle:      $bundle"
echo "binary:      $(lipo -archs "$stage/server/$name")"
echo "fileSha256:  $sha"
echo "release URL: https://github.com/kaanyeyrek/$name/releases/download/$version/$name-$version.mcpb"
grep -q "\"fileSha256\": \"$sha\"" "$root/server.json" && echo "server.json: fileSha256 matches" || echo "server.json: fileSha256 differs; run with --update-server-json after the final build"

#!/bin/zsh
# build.sh — compile the plugin into the executable that `entry` names in manifest.json.
#
#   ./build.sh              → ./pixels
#   ./build.sh some/path    → another output file
#
# Needs the Swift toolchain (Xcode, or `xcode-select --install`). The result is a
# self-contained command-line program: it runs on machines without the toolchain.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT="${1:-$DIR/pixels}"
LIBRARY="$DIR/PluginLinkClient.swift"
if [[ ! -f "$LIBRARY" ]]; then
  # The template carries no copy of the library. Inside the repository it sits next to the templates.
  LIBRARY="$DIR/../../swift/PluginLinkClient.swift"
fi
[[ -f "$LIBRARY" ]] || {
  print -u2 "PluginLinkClient.swift is missing; run: Scripts/dev/plugin_sdk.sh vendor-swift $DIR"
  exit 1
}

mkdir -p "$(dirname "$OUTPUT")"
swiftc -O "$LIBRARY" "$DIR/main.swift" -o "$OUTPUT"
print "$OUTPUT"

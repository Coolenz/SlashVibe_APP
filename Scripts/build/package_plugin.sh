#!/bin/zsh
# package_plugin.sh — packs a plugin source directory into a plugin package (zip; the package is isomorphic to the install directory, see
# docs/modules/EmbeddedSystemIntegration/plugin-package-v1.md "Package format"), used for
# App "Plugin Management › Import Plugin" install (a plugin folder can also be chosen directly). Official plugins are not bundled with the App and are installed separately this way.
#
#   ./Scripts/build/package_plugin.sh path/to/my-plugin # → dist/plugins/<id>-<version>.zip
#   ./Scripts/build/package_plugin.sh path/to/my-plugin out.zip # specify the output path

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SOURCE="${1:?usage: package_plugin.sh <plugin-dir> [output.zip]}"
SOURCE="$(cd "$SOURCE" && pwd)"
MANIFEST="$SOURCE/manifest.json"
[[ -f "$MANIFEST" ]] || { print -u2 "no manifest.json in $SOURCE"; exit 1; }

ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$MANIFEST")"
VERSION="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$MANIFEST")"
OUTPUT="${2:-$ROOT_DIR/dist/plugins/$ID-$VERSION.zip}"
mkdir -p "$(dirname "$OUTPUT")"

# The package root directory name takes the source directory name (on install the new directory name takes the package root; see plugin-package-v1).
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
/usr/bin/ditto --norsrc --noextattr --noqtn "$SOURCE" "$STAGING/$(basename "$SOURCE")"
find "$STAGING" -name .DS_Store -delete
rm -f "$OUTPUT"
/usr/bin/ditto -c -k --norsrc --noextattr --noqtn --keepParent "$STAGING/$(basename "$SOURCE")" "$OUTPUT"
print "$OUTPUT"

#!/bin/zsh
# plugin_sdk.sh — put the official plugin SDK into a plugin directory, and install
# a plugin directory for the app to pick up.
#
#   ./Scripts/dev/plugin_sdk.sh vendor <plugin-dir>      copy the Node client library into <plugin-dir>/node_modules/slashvibe
#   ./Scripts/dev/plugin_sdk.sh vendor-swift <plugin-dir>  copy the Swift client source PluginLinkClient.swift into <plugin-dir>
#   ./Scripts/dev/plugin_sdk.sh sync <plugin-dir>          mirror <plugin-dir> to ~/.slashvibe/plugins/<directory name>/
#
# The app never runs a package manager, so a Node plugin has to carry the library
# itself. Run `vendor` again whenever the library changes; the same goes for
# `vendor-swift`, which overwrites the copy in the plugin directory.
#
# `sync` copies instead of symlinking because the app scans real directories
# only. The mirrored folder gets the name an import of the same directory would
# get, so the two ways to install update one install.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SDK_DIR="$ROOT_DIR/sdk/node"
PLUGINS_DIR="${HOME}/.slashvibe/plugins"

usage() { print -u2 "usage: plugin_sdk.sh vendor|vendor-swift|sync <plugin-dir>"; exit 2; }

manifest_field() {
  /usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"
}

COMMAND="${1:-}"
SOURCE_ARG="${2:-}"
[[ -n "$SOURCE_ARG" ]] || usage
SOURCE="$(cd "$SOURCE_ARG" 2>/dev/null && pwd)" || { print -u2 "no such directory: $SOURCE_ARG"; exit 1; }
[[ -f "$SOURCE/manifest.json" ]] || { print -u2 "no manifest.json in $SOURCE"; exit 1; }
ID="$(manifest_field "$SOURCE/manifest.json" id)"

case "$COMMAND" in
vendor)
  [[ -f "$SDK_DIR/dist/index.js" ]] || {
    print -u2 "the library is not built; run: cd sdk/node && npm install && npm run build"
    exit 1
  }
  DEST="$SOURCE/node_modules/slashvibe"
  if [[ -d "$DEST" && ! -f "$DEST/dist/index.js" ]]; then
    # Not a copy of this library: replacing it could break a plugin that depends on it.
    print -u2 "$DEST holds a different package; remove it yourself to have it replaced"
    exit 1
  fi
  rm -rf "$DEST"
  mkdir -p "$DEST"
  /usr/bin/ditto "$SDK_DIR/dist" "$DEST/dist"
  /bin/cp "$SDK_DIR/package.json" "$DEST/package.json"
  print "copied slashvibe $(manifest_field "$SDK_DIR/package.json" version) to $DEST"
  ;;
vendor-swift)
  /bin/cp "$ROOT_DIR/sdk/swift/PluginLinkClient.swift" "$SOURCE/PluginLinkClient.swift"
  print "copied PluginLinkClient.swift to $SOURCE"
  ;;
sync)
  DEST="$PLUGINS_DIR/${SOURCE:t}"
  if [[ -f "$DEST/manifest.json" && "$(manifest_field "$DEST/manifest.json" id)" != "$ID" ]]; then
    print -u2 "$DEST holds another plugin; rename the source directory to install under a new name"
    exit 1
  fi
  if [[ -e "$DEST" && ! -f "$DEST/manifest.json" ]]; then
    print -u2 "$DEST exists and is not a plugin directory; not touching it"
    exit 1
  fi
  for manifest in "$PLUGINS_DIR"/*/manifest.json(N); do
    [[ "${manifest:h}" == "$DEST" ]] && continue
    if [[ "$(manifest_field "$manifest" id 2>/dev/null || true)" == "$ID" ]]; then
      print -u2 "warning: ${manifest:h} declares the same id ($ID); the app will find two plugins with it"
    fi
  done
  mkdir -p "$PLUGINS_DIR"
  /usr/bin/rsync -a --delete --exclude .DS_Store --exclude .git/ "$SOURCE/" "$DEST/"
  print "mirrored to $DEST"
  if /usr/bin/pgrep -x SlashVibeApp >/dev/null 2>&1; then
    print "the app scans plugins when it starts: import the folder to install it now, or restart the app"
  fi
  ;;
*)
  usage
  ;;
esac

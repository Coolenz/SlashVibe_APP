#!/bin/zsh

# Design token check: Features must not hardcode font sizes; use the semantic font sizes from Typography
# (display / pageTitle / chapterTitle / sectionTitle / body / control / caption / micro / mono / symbol).
# Exceptions: the onboarding pages (reading proportions are handled separately) and PluginDeviceScreen (drawn for the device's 800×480 screen).

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
FEATURES="$ROOT_DIR/Sources/SlashVibeApp/Features"

hits=$(grep -rnE 'Typography\.(geist|spaceGrotesk)\(size|\.system\(size:' "$FEATURES" --include='*.swift' \
    | grep -v '/Features/Onboarding/' \
    | grep -v '/Features/Plugins/PluginDeviceScreen.swift' || true)

if [[ -n "$hits" ]]; then
    print -r -- "design tokens: hard-coded font sizes in Features (use Typography roles):"
    print -r -- "${hits//$ROOT_DIR\//}"
    exit 1
fi
print "design tokens check: OK"

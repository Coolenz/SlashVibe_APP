#!/bin/zsh
#
# build_dmg.sh — SlashVibe DMG installer with drag-to-Applications layout.
#
# Classic create-dmg flow: stage the volume contents, create a read-write image,
# let Finder itself write the .DS_Store (icon view, background picture, icon
# positions) via a short AppleScript, then convert to compressed UDZO.
#
# One-time setup per machine: the Finder AppleScript step triggers a
# "Wants to control Finder" automation prompt for the calling terminal app — approve it.
#
# Usage:
#   ./Scripts/build/build_dmg.sh                            # full: build release app, then DMG (Finder layout)
#   ./Scripts/build/build_dmg.sh --skip-build               # reuse existing dist/SlashVibe.app
#   ./Scripts/build/build_dmg.sh --layout template          # headless layout from a committed .DS_Store template (CI)
#   ./Scripts/build/build_dmg.sh --export-template          # Finder-layout build, then extract .DS_Store into
#                                                     # Scripts/build/dmg/template/DS_Store for --layout template
#
# Two layouts:
#   finder   — the classic flow below: Finder itself writes the .DS_Store via
#              AppleScript. Best fidelity (background, icon positions, volume
#              icon flag); requires a GUI session + a one-time Finder
#              automation approval, so it only runs on a dev machine.
#   template — copies Scripts/build/dmg/template/DS_Store into the staging volume and
#              skips Finder entirely (one hdiutil create, no mount loop). Used
#              by CI, where no Finder automation consent can be granted. The
#              template's icon positions / background reference resolve because
#              the volume name, file names and paths are identical every build;
#              only the volume custom-icon flag (SetFile) is lost.
#
# Layout constants must stay in sync with Scripts/build/dmg/dmg_background.swift.
# Background is the Finder *content* size (720×476). Window bounds add a 28pt
# title bar. 128pt icons; AppleScript `position` is the icon *center*,
# (186, 226) / (534, 226). The extra 16pt of height is a scroller gutter so
# the overlay bar from parked hidden files does not cover the install hint.
#
# Support files (.background, .VolumeIcon.icns, …) cannot be hidden from
# AppleShowAllFiles. create-dmg / appdmg park them just past the right edge
# (`contentWidth + 100`) then put the visible icons back. That keeps them out
# of the default viewport; a tiny overlay scrollbar is the accepted tradeoff.
# {10000,10000} is what made this window scroll a long way.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
APP_NAME="SlashVibe.app"
APP_PATH="$ROOT_DIR/dist/$APP_NAME"
VOL_NAME="SlashVibe"
RELEASE_DIR="$ROOT_DIR/release"
WORDMARK_SRC="$ROOT_DIR/Sources/SlashVibeApp/Resources/Assets.xcassets/SlashVibeWordmark.imageset/logo.png"
BACKGROUND_GEN="$ROOT_DIR/Scripts/build/dmg/dmg_background.swift"

CONTENT_WIDTH=720
CONTENT_HEIGHT=476
TITLEBAR_HEIGHT=28
WINDOW_X=200
WINDOW_Y=120
WINDOW_BOUNDS="{$WINDOW_X, $WINDOW_Y, $((WINDOW_X + CONTENT_WIDTH)), $((WINDOW_Y + CONTENT_HEIGHT + TITLEBAR_HEIGHT))}"
ICON_SIZE=128
TEXT_SIZE=12
APP_ICON_POS="{186, 226}"
APPS_ICON_POS="{534, 226}"
# create-dmg: `set position of every item to {theBottomRightX + 100, 100}`
# (window-relative). 10000px off-canvas is what created the long scroll.
HIDDEN_PARK_POS="{$((CONTENT_WIDTH + 100)), 100}"

SKIP_BUILD=0
EXPORT_TEMPLATE=0
LAYOUT="finder"
while (( $# > 0 )); do
    case "$1" in
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --export-template)
            EXPORT_TEMPLATE=1
            LAYOUT="finder"
            shift
            ;;
        --layout)
            [[ -n "${2:-}" ]] || { echo "--layout requires an argument: finder|template" >&2; exit 1; }
            LAYOUT="$2"
            shift 2
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: $0 [--skip-build] [--layout finder|template] [--export-template]" >&2
            exit 1
            ;;
    esac
done

case "$LAYOUT" in
    finder|template) ;;
    *)
        echo "Unknown layout: $LAYOUT (expected finder or template)" >&2
        exit 1
        ;;
esac

TEMPLATE_DS_STORE="$ROOT_DIR/Scripts/build/dmg/template/DS_Store"

WORK_DIR=""
MOUNTED=0

cleanup() {
    if [[ "$MOUNTED" -eq 1 ]]; then
        hdiutil detach "/Volumes/$VOL_NAME" -force >/dev/null 2>&1 || true
    fi
    [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]] && rm -rf "$WORK_DIR"
}
trap cleanup EXIT INT TERM

cd "$ROOT_DIR"

# ---------------------------------------------------------------- build / verify app

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    "$ROOT_DIR/Scripts/build/build_app.sh" qas
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "App bundle not found: $APP_PATH" >&2
    echo "Run without --skip-build, or call Scripts/build/build_app.sh qas first." >&2
    exit 1
fi

# Also enforce this when --skip-build reuses an existing app.
python3 "$ROOT_DIR/Scripts/check_device_firmware.py" --require-tracked --app "$APP_PATH"

APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
if [[ -z "$APP_VERSION" ]]; then
    echo "CFBundleShortVersionString missing in $APP_PATH/Contents/Info.plist" >&2
    exit 1
fi

if [[ ! -f "$WORDMARK_SRC" ]]; then
    echo "Wordmark asset missing: $WORDMARK_SRC" >&2
    exit 1
fi

# The AppleScript below addresses the mounted disk by name, so refuse to proceed
# if something else already occupies /Volumes/SlashVibe.
if [[ -d "/Volumes/$VOL_NAME" ]]; then
    echo "/Volumes/$VOL_NAME is already mounted — unmount it first:" >&2
    echo "  hdiutil detach /Volumes/$VOL_NAME" >&2
    exit 1
fi

# ---------------------------------------------------------------- staging

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/slashvibe-dmg.XXXXXX")"
STAGING_DIR="$WORK_DIR/staging"
mkdir -p "$STAGING_DIR/.background"

echo "==> Staging volume contents"
# ditto preserves code signatures and metadata where cp -R does not.
ditto "$APP_PATH" "$STAGING_DIR/$APP_NAME"
python3 "$ROOT_DIR/Scripts/check_device_firmware.py" --app "$STAGING_DIR/$APP_NAME"
ln -s /Applications "$STAGING_DIR/Applications"

echo "==> Rendering installer background (v$APP_VERSION)"
swift "$BACKGROUND_GEN" \
    --output "$STAGING_DIR/.background/background.png" \
    --wordmark "$WORDMARK_SRC" \
    --version "$APP_VERSION"
if [[ ! -f "$STAGING_DIR/.background/background.png" ]]; then
    echo "Background generation failed" >&2
    exit 1
fi

VOLUME_ICON="$APP_PATH/Contents/Resources/AppIcon.icns"
if [[ -f "$VOLUME_ICON" ]]; then
    ditto "$VOLUME_ICON" "$STAGING_DIR/.VolumeIcon.icns"
else
    echo "Warning: $VOLUME_ICON not found — DMG will use the generic volume icon" >&2
fi

if [[ "$LAYOUT" == "template" ]]; then
    if [[ ! -f "$TEMPLATE_DS_STORE" ]]; then
        echo "Template not found: $TEMPLATE_DS_STORE" >&2
        echo "Generate it once on a GUI machine: ./Scripts/build/build_dmg.sh --export-template" >&2
        exit 1
    fi
    ditto "$TEMPLATE_DS_STORE" "$STAGING_DIR/.DS_Store"
fi

# ---------------------------------------------------------------- image + Finder layout

mkdir -p "$RELEASE_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
DMG_PATH="${SLASHVIBE_DMG_OUTPUT:-$RELEASE_DIR/SlashVibe-$STAMP.dmg}"
rm -f "$DMG_PATH"

if [[ "$LAYOUT" == "template" ]]; then
    echo "==> Creating compressed image from staging (template layout)"
    # Parity with the Finder flow's hide_support_files, applied to staging
    # before the image is sealed.
    chflags hidden "$STAGING_DIR/.background" 2>/dev/null || true
    if [[ -f "$STAGING_DIR/.VolumeIcon.icns" ]]; then
        chflags hidden "$STAGING_DIR/.VolumeIcon.icns" 2>/dev/null || true
    fi
    hdiutil create \
        -volname "$VOL_NAME" \
        -srcfolder "$STAGING_DIR" \
        -format UDZO \
        -imagekey zlib-level=9 \
        -ov \
        "$DMG_PATH" >/dev/null
else

echo "==> Creating read-write image"
RW_DMG="$WORK_DIR/SlashVibe-rw.dmg"
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -format UDRW \
    -fs HFS+ \
    -ov \
    "$RW_DMG" >/dev/null

hdiutil attach "$RW_DMG" -readwrite -nobrowse >/dev/null
MOUNTED=1

VOL_PATH="/Volumes/$VOL_NAME"

if command -v SetFile >/dev/null && [[ -f "$VOL_PATH/.VolumeIcon.icns" ]]; then
    # Flag the volume to use its custom icon.
    SetFile -a C "$VOL_PATH" || echo "Warning: SetFile failed — generic volume icon will be used" >&2
fi

echo "==> Writing folder layout via Finder"
hide_support_files() {
    if command -v SetFile >/dev/null; then
        SetFile -a V "$VOL_PATH/.background" 2>/dev/null || true
        if [[ -f "$VOL_PATH/.VolumeIcon.icns" ]]; then
            SetFile -a V "$VOL_PATH/.VolumeIcon.icns" 2>/dev/null || true
        fi
    fi
    chflags hidden "$VOL_PATH/.background" 2>/dev/null || true
    if [[ -f "$VOL_PATH/.VolumeIcon.icns" ]]; then
        chflags hidden "$VOL_PATH/.VolumeIcon.icns" 2>/dev/null || true
    fi
}

run_finder_layout() {
    # macOS 26 Finder dictionary: per-view options ("icon view options"), no generic
    # "view options" property. On older macOS use "the view options of the
    # container window" instead.
    #
    # Close / reopen + set bounds twice: Finder otherwise drops the background
    # picture or clamps a window whose origin sits under the menu bar.
    # create-dmg parks every item just past the right edge, then puts the
    # visible icons back — that is what actually hides support files from
    # AppleShowAllFiles without a 10000px scroll.
    osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to $WINDOW_BOUNDS
        delay 0.4
        set the bounds of container window to $WINDOW_BOUNDS
        set background picture of icon view options of container window to file ".background:background.png"
        set arrangement of icon view options of container window to not arranged
        set icon size of icon view options of container window to $ICON_SIZE
        set text size of icon view options of container window to $TEXT_SIZE
        tell container window
            try
                set position of every item to $HIDDEN_PARK_POS
            end try
        end tell
        try
            set position of item ".background" to $HIDDEN_PARK_POS
        end try
        try
            set position of item ".VolumeIcon.icns" to {$((CONTENT_WIDTH + 100)), 220}
        end try
        set position of item "$APP_NAME" of container window to $APP_ICON_POS
        set position of item "Applications" of container window to $APPS_ICON_POS
        close
    end tell
end tell
APPLESCRIPT
}

if ! run_finder_layout; then
    echo "Finder layout failed." >&2
    echo "If an automation permission prompt appeared, approve it and re-run." >&2
    echo "If the script timed out waiting, check System Settings → Privacy &" >&2
    echo "Security → Automation for your terminal app." >&2
    exit 1
fi

hide_support_files

osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set the bounds of container window to $WINDOW_BOUNDS
        tell container window
            try
                set position of every item to $HIDDEN_PARK_POS
            end try
        end tell
        try
            set position of item ".background" to $HIDDEN_PARK_POS
        end try
        try
            set position of item ".VolumeIcon.icns" to {$((CONTENT_WIDTH + 100)), 220}
        end try
        set position of item "$APP_NAME" of container window to $APP_ICON_POS
        set position of item "Applications" of container window to $APPS_ICON_POS
        delay 1
        close
    end tell
end tell
APPLESCRIPT

# Give Finder a moment to flush .DS_Store before detaching.
sleep 2

if command -v bless >/dev/null; then
    bless --folder "$VOL_PATH" --openfolder "$VOL_PATH" 2>/dev/null || true
fi

echo "==> Detaching"
DETACHED=0
for attempt in 1 2 3; do
    if hdiutil detach "$VOL_PATH" >/dev/null 2>&1; then
        DETACHED=1
        break
    fi
    sleep 2
done
if [[ "$DETACHED" -ne 1 ]]; then
    hdiutil detach "$VOL_PATH" -force >/dev/null
fi
MOUNTED=0

# ---------------------------------------------------------------- compress (finder layout)

echo "==> Converting to compressed UDZO"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null
fi

hdiutil verify "$DMG_PATH" >/dev/null
echo "Verified: $DMG_PATH"

echo
echo "DMG installer created at:"
echo "  $DMG_PATH"
echo "Contents: SlashVibe $APP_VERSION + Applications symlink + drag-to-install layout"

if (( EXPORT_TEMPLATE )); then
    echo "==> Extracting .DS_Store template from the finished DMG"
    hdiutil attach "$DMG_PATH" -readonly -nobrowse >/dev/null
    MOUNTED=1
    if [[ ! -f "/Volumes/$VOL_NAME/.DS_Store" ]]; then
        echo "Mounted volume has no .DS_Store — Finder layout did not run?" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$TEMPLATE_DS_STORE")"
    ditto "/Volumes/$VOL_NAME/.DS_Store" "$TEMPLATE_DS_STORE"
    hdiutil detach "/Volumes/$VOL_NAME" >/dev/null
    MOUNTED=0
    echo "Template saved: $TEMPLATE_DS_STORE"
    echo "Commit it — CI builds (--layout template) copy it into their staging volume."
fi

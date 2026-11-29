#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

BUILD_TIER="dev"
CONFIG_OVERRIDE=""
BUILD_ENV=""
APP_SIGNING_PROFILE="developer"
FIRMWARE_SCREEN=0
# The open-source edition (--oss) does not assemble the software update check; the backend address and SlashVibe Cloud recognition (available after login) are the same as the official edition (Config/Environments/*.xcconfig).
SOFTWARE_UPDATE="YES"
while (( $# > 0 )); do
    case "$1" in
        dev|qas)
            BUILD_TIER="$1"
            shift
            ;;
        --config)
            [[ -n "${2:-}" ]] || { echo "--config requires an argument: debug|release" >&2; exit 1; }
            case "$2" in
                debug|Debug|release|Release) CONFIG_OVERRIDE="$2" ;;
                *)
                    echo "Unknown --config: $2 (expected debug or release)" >&2
                    exit 1
                    ;;
            esac
            shift 2
            ;;
        --env)
            [[ -n "${2:-}" ]] || { echo "--env requires an argument: dev|qas|local" >&2; exit 1; }
            BUILD_ENV="$2"
            shift 2
            ;;
        --local-signing)
            APP_SIGNING_PROFILE="local"
            shift
            ;;
        --firmware-screen)
            FIRMWARE_SCREEN=1
            shift
            ;;
        --oss)
            SOFTWARE_UPDATE="NO"
            shift
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: $0 [dev|qas] [--config debug|release] [--env dev|qas|local] [--local-signing] [--firmware-screen] [--oss]" >&2
            exit 1
            ;;
    esac
done

# Tier = one build grade: Xcode configuration + default env file (endpoints and
# update channel ride the same file) + default signing identity. prod lands
# together with Config/Environments/prod.xcconfig and its CLI/CI entries.
case "$BUILD_TIER" in
    dev)
        TIER_DEFAULT_CONFIG="Debug"
        TIER_DEFAULT_ENV="dev"
        ;;
    qas)
        TIER_DEFAULT_CONFIG="Release"
        TIER_DEFAULT_ENV="qas"
        ;;
esac

XCODE_CONFIGURATION="${CONFIG_OVERRIDE:-$TIER_DEFAULT_CONFIG}"
case "$XCODE_CONFIGURATION" in
    debug|Debug)
        XCODE_CONFIGURATION="Debug"
        DEFAULT_SIGNING_IDENTITY="Apple Development"
        ;;
    release|Release)
        XCODE_CONFIGURATION="Release"
        DEFAULT_SIGNING_IDENTITY="Developer ID Application"
        ;;
esac

# Effective env = explicit --env, else the tier default. The Debug/Release base
# configurations already include dev/qas respectively, so -xcconfig is only
# needed when the effective env differs from the configuration's own include.
EFFECTIVE_ENV="${BUILD_ENV:-$TIER_DEFAULT_ENV}"
case "$EFFECTIVE_ENV" in
    dev|qas|local) ;;
    *)
        echo "Unknown env: $EFFECTIVE_ENV (expected dev|qas|local)" >&2
        exit 1
        ;;
esac
BUILTIN_INCLUDE_ENV="$([[ "$XCODE_CONFIGURATION" == "Debug" ]] && echo dev || echo qas)"
typeset -a ENDPOINT_OVERRIDE_ARGS
ENDPOINT_OVERRIDE_ARGS=()
if [[ "$EFFECTIVE_ENV" != "$BUILTIN_INCLUDE_ENV" ]]; then
    ENDPOINT_CONFIG="$ROOT_DIR/Config/Environments/$EFFECTIVE_ENV.xcconfig"
    [[ -f "$ENDPOINT_CONFIG" ]] || { echo "Missing backend config: $ENDPOINT_CONFIG" >&2; exit 1; }
    ENDPOINT_OVERRIDE_ARGS=(-xcconfig "$ENDPOINT_CONFIG")
fi

BUILT_APP_NAME="SlashVibe.app"
APP_NAME="$BUILT_APP_NAME"
APP_DIR="$ROOT_DIR/dist/$APP_NAME"
PROJECT_PATH="$ROOT_DIR/SlashVibe.xcodeproj"
SCHEME_NAME="SlashVibe"
DERIVED_DATA_PATH="$ROOT_DIR/.build/xcode-derived-data"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-$DEFAULT_SIGNING_IDENTITY}"

# Release inputs must survive a fresh checkout; do not depend on local drop folders.
if [[ "$XCODE_CONFIGURATION" == "Release" ]]; then
    python3 "$ROOT_DIR/Scripts/check_device_firmware.py" --require-tracked
else
    python3 "$ROOT_DIR/Scripts/check_device_firmware.py"
fi

# Optional release version override (CI passes the workflow-dispatch input so
# releases are versioned outside the pbxproj edit loop).
# Signing policy (all CLI builds: Manual + the concrete certificate name +
# empty DEVELOPMENT_TEAM) lives in lib/signing.zsh — see why there.
# Preserve the explicit profile because sourcing the library sets its default.
REQUESTED_APP_SIGNING_PROFILE="$APP_SIGNING_PROFILE"
source "$ROOT_DIR/Scripts/lib/signing.zsh"

if ! set_codesign_overrides "$SIGNING_IDENTITY"; then
    echo "Signing identity not found: $SIGNING_IDENTITY" >&2
    echo "Create it via Xcode > Settings > Accounts > (team) > Manage Certificates" >&2
    echo "('Apple Development'), or developer.apple.com > Certificates" >&2
    echo "('Developer ID Application'; needs Admin / Account Holder)." >&2
    echo "For an ad-hoc local smoke build: SIGNING_IDENTITY=- $0 --local-signing" >&2
    exit 1
fi

set_app_signing_profile "$XCODE_CONFIGURATION" "$REQUESTED_APP_SIGNING_PROFILE"

# Optional release version override (CI passes the workflow-dispatch input so
# releases are versioned outside the pbxproj edit loop).
typeset -a VERSION_OVERRIDE_ARGS
if [[ -n "${SLASHVIBE_VERSION:-}" ]]; then
    VERSION_OVERRIDE_ARGS=("MARKETING_VERSION=$SLASHVIBE_VERSION")
fi

cd "$ROOT_DIR"

xcodebuild \
    -project "$PROJECT_PATH" \
    -scheme "$SCHEME_NAME" \
    -configuration "$XCODE_CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    "${CODESIGN_OVERRIDE_ARGS[@]}" \
    "${VERSION_OVERRIDE_ARGS[@]}" \
    "${ENDPOINT_OVERRIDE_ARGS[@]}" \
    "SLASHVIBE_SOFTWARE_UPDATE=$SOFTWARE_UPDATE" \
    build

BUILT_APP_DIR="$DERIVED_DATA_PATH/Build/Products/$XCODE_CONFIGURATION/$BUILT_APP_NAME"
if [[ ! -d "$BUILT_APP_DIR" ]]; then
    echo "Expected built app not found: $BUILT_APP_DIR" >&2
    exit 1
fi

# The device window and the device preview in the settings page are drawn with the real firmware UI (the same rendering library as the exploration edition's simulated Screen):
# compiled from the screen firmware repository; for source caching and preparation see Scripts/demo/build_firmware_screen.sh.
# It is not embedded by default; when not embedded, both places show "Preview unavailable".
FIRMWARE_SCREEN_EMBEDDED=0
# Incremental DerivedData retains the rendering library embedded last time (including libNaturalMappingFirmware.dylib from before the rename),
# so clear it first, leaving only the one decided for this build in Frameworks; after clearing, the host App must be re-signed.
FRAMEWORKS_PRUNED=0
for stale in libSlashVibeFirmwareScreen.dylib libNaturalMappingFirmware.dylib; do
    if [[ -e "$BUILT_APP_DIR/Contents/Frameworks/$stale" ]]; then
        rm -f "$BUILT_APP_DIR/Contents/Frameworks/$stale"
        FRAMEWORKS_PRUNED=1
    fi
done
if (( FIRMWARE_SCREEN )); then
    "$ROOT_DIR/Scripts/demo/build_firmware_screen.sh"
    mkdir -p "$BUILT_APP_DIR/Contents/Frameworks"
    cp "$ROOT_DIR/.build/firmware-screen/libSlashVibeFirmwareScreen.dylib" "$BUILT_APP_DIR/Contents/Frameworks/"
    codesign --force --sign "$RESOLVED_SIGNING_KEY" --options runtime --timestamp=none \
        "$BUILT_APP_DIR/Contents/Frameworks/libSlashVibeFirmwareScreen.dylib"
    FIRMWARE_SCREEN_EMBEDDED=1
fi

if [[ "$APP_SIGNING_PROFILE" == "local" ]]; then
    # Re-sign only the host app; do not give frameworks/helpers unnecessary
    # entitlements. Keep hardened runtime, with this one local-only exception.
    codesign --force --sign "$RESOLVED_SIGNING_KEY" --options runtime \
        --timestamp=none --entitlements "$ROOT_DIR/Config/SlashVibe.local.entitlements" \
        "$BUILT_APP_DIR"
elif (( FIRMWARE_SCREEN_EMBEDDED || FRAMEWORKS_PRUNED )); then
    # Info.plist or Frameworks changed: re-sign the host App with the same identity, preserving the entitlements xcodebuild signed in.
    codesign --force --sign "$RESOLVED_SIGNING_KEY" --options runtime \
        --preserve-metadata=entitlements --timestamp=none "$BUILT_APP_DIR"
fi

APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT_APP_DIR/Contents/Info.plist")"
if [[ -n "${SLASHVIBE_VERSION:-}" && "$APP_VERSION" != "${SLASHVIBE_VERSION:-}" ]]; then
    echo "ERROR: built app version $APP_VERSION does not match requested version $SLASHVIBE_VERSION." >&2
    echo 'Check that CFBundleShortVersionString references $(MARKETING_VERSION) in Config/Info.plist.' >&2
    exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$(dirname "$APP_DIR")"
rsync -a --delete "$BUILT_APP_DIR/" "$APP_DIR/"

# Signature gate: the app (and every nested framework / helper) must verify
# before anything ships out of dist/.
codesign --verify --deep --strict "$APP_DIR"
python3 "$ROOT_DIR/Scripts/check_device_firmware.py" --app "$APP_DIR"

if [[ "$APP_SIGNING_PROFILE" != "local" ]]; then
    if codesign -dvv "$APP_DIR" 2>&1 | grep '^TeamIdentifier=not set' >/dev/null; then
        echo "ERROR: developer-signed app has no Apple TeamIdentifier; refusing distribution output." >&2
        exit 1
    fi
    # --verify accepts an adhoc (linker-signed) helper as "valid"; the launch-time
    # Library Validation and notarization downstream do not. Every nested helper
    # must carry the team signature via its copy phase's CodeSignOnCopy.
    for helper in "$APP_DIR/Contents/Resources/Helpers"/*; do
        if codesign -dvv "$helper" 2>&1 | grep '^TeamIdentifier=not set' >/dev/null; then
            echo "ERROR: helper $(basename "$helper") carries no TeamIdentifier;" >&2
            echo "check that its Copy Files phase has CodeSignOnCopy enabled." >&2
            exit 1
        fi
    done
fi

# Notarization pre-flight: fail here in minutes, not at Apple's notary an hour
# later. The release-only checks below assert the two signature properties
# Apple rejects on that xcodebuild does not surface anywhere else:
# - no debugging-only get-task-allow entitlement (injected while
#   CODE_SIGN_INJECT_BASE_ENTITLEMENTS is YES; the project's Release
#   configuration sets it to NO — keep it there, not in this script)
# - a secure timestamp on the Developer ID signature (OTHER_CODE_SIGN_FLAGS
#   above; ad-hoc builds cannot timestamp and stay out of this branch)
if [[ "$XCODE_CONFIGURATION" == "Release" && "$APP_SIGNING_PROFILE" == "developer" ]]; then
    # Consume all codesign output: grep -q exits early on a match and can make
    # codesign fail with SIGPIPE (141), which pipefail treats as a failed check.
    if codesign -d --entitlements - --xml "$APP_DIR" 2>/dev/null | grep "get-task-allow" >/dev/null; then
        echo "ERROR: release signature carries the get-task-allow entitlement;" >&2
        echo "notarization would reject it. Check CODE_SIGN_INJECT_BASE_ENTITLEMENTS in the app target's Release configuration." >&2
        exit 1
    fi
    if ! codesign -dvvv "$APP_DIR" 2>&1 | grep "^Timestamp=" >/dev/null; then
        echo "ERROR: release signature has no secure timestamp; notarization would reject it." >&2
        echo "Check the OTHER_CODE_SIGN_FLAGS=--timestamp injection above." >&2
        exit 1
    fi
    echo "Notarization pre-flight passed (no get-task-allow, secure timestamp present)"
fi

echo "App bundle created at:"
echo "  $APP_DIR"
echo "Version: $APP_VERSION"
if [[ "$APP_SIGNING_PROFILE" == "local" ]]; then
    echo "LOCAL TEST BUILD ONLY: not a Developer ID / notarized release."
    echo "Library validation exception is limited to this app, not system settings."
fi
echo "Backend origins (from built Info.plist):"
for service in Speech Auth User; do
    origin="$(/usr/libexec/PlistBuddy -c "Print :SlashVibe${service}Origin" "$APP_DIR/Contents/Info.plist")"
    echo "  $service: $origin"
done
echo "Tier: $BUILD_TIER (env $EFFECTIVE_ENV, $XCODE_CONFIGURATION)"
echo "Update channel: $(/usr/libexec/PlistBuddy -c 'Print :SlashVibeUpdateChannel' "$APP_DIR/Contents/Info.plist")"
echo "Signed with:"
echo "  $RESOLVED_SIGNING_IDENTITY"
echo "Signature details:"
codesign -dv "$APP_DIR" 2>&1 | grep -E "^TeamIdentifier|^Authority=|^Identifier=" | sed 's/^/  /'
echo
echo "To launch it:"
echo "  open \"$APP_DIR\""

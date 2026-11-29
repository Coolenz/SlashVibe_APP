#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${1:?usage: qualify_screen_config_v4.sh </dev/cu.usbmodem...> <expected-version>}"
EXPECTED_VERSION="${2:?usage: qualify_screen_config_v4.sh </dev/cu.usbmodem...> <expected-version>}"
DERIVED_DATA_PATH="$ROOT_DIR/.build/xcode-derived-data"
TEST_TARGET='SlashVibeLogicTests'
TEST_ID="$TEST_TARGET/ScreenSettingsV4HILTests/productTransportPersistsAndReconcilesAuthoritativeSettings()"

if [[ ! -c "$PORT" ]]; then
    echo "V4 CDC port unavailable: $PORT" >&2
    exit 1
fi
if [[ ! "$EXPECTED_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
    echo "Expected firmware version must be numeric major.minor.patch: $EXPECTED_VERSION" >&2
    exit 1
fi
if lsof "$PORT" >/dev/null 2>&1; then
    echo "V4 CDC port already has an owner; quit the App or serial terminal first: $PORT" >&2
    lsof "$PORT" >&2
    exit 1
fi

xcodebuild \
    -project "$ROOT_DIR/SlashVibe.xcodeproj" \
    -scheme "$TEST_TARGET" \
    -configuration Debug \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    -destination 'platform=macOS' \
    -skipMacroValidation \
    -parallel-testing-enabled NO \
    build-for-testing

XCTESTRUN_FILES=("$DERIVED_DATA_PATH"/Build/Products/${TEST_TARGET}_*.xctestrun(N))
if (( ${#XCTESTRUN_FILES[@]} != 1 )); then
    echo "Expected exactly one .xctestrun, found ${#XCTESTRUN_FILES[@]}." >&2
    exit 1
fi

QUALIFICATION_XCTESTRUN="$DERIVED_DATA_PATH/Build/Products/${TEST_TARGET}ConfigV4-$$.xctestrun"
trap 'rm -f "$QUALIFICATION_XCTESTRUN"' EXIT
cp "${XCTESTRUN_FILES[1]}" "$QUALIFICATION_XCTESTRUN"
plutil -replace "$TEST_TARGET.EnvironmentVariables.SLASHVIBE_V4_CONFIG_HIL_PORT" \
    -string "$PORT" \
    "$QUALIFICATION_XCTESTRUN"
plutil -replace "$TEST_TARGET.EnvironmentVariables.SLASHVIBE_V4_CONFIG_HIL_VERSION" \
    -string "$EXPECTED_VERSION" \
    "$QUALIFICATION_XCTESTRUN"

INJECTED_PORT="$(plutil -extract "$TEST_TARGET.EnvironmentVariables.SLASHVIBE_V4_CONFIG_HIL_PORT" raw -o - "$QUALIFICATION_XCTESTRUN")"
INJECTED_VERSION="$(plutil -extract "$TEST_TARGET.EnvironmentVariables.SLASHVIBE_V4_CONFIG_HIL_VERSION" raw -o - "$QUALIFICATION_XCTESTRUN")"
if [[ "$INJECTED_PORT" != "$PORT" || "$INJECTED_VERSION" != "$EXPECTED_VERSION" ]]; then
    echo "HIL parameters were not written into .xctestrun correctly; refusing to start the test." >&2
    exit 1
fi

xcodebuild \
    -xctestrun "$QUALIFICATION_XCTESTRUN" \
    -destination 'platform=macOS' \
    -parallel-testing-enabled NO \
    -only-testing:"$TEST_ID" \
    test-without-building

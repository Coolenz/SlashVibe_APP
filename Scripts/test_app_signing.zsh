#!/bin/zsh
# Regression checks for the app's local-vs-distribution signing policy.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/Scripts/lib/signing.zsh"

assert_arg() {
    [[ "${CODESIGN_OVERRIDE_ARGS[(Ie)$1]}" -gt 0 ]] || {
        echo "Missing signing override: $1" >&2
        exit 1
    }
}

configure() {
    RESOLVED_SIGNING_IDENTITY="$1"
    CODESIGN_OVERRIDE_ARGS=()
    set_app_signing_profile "$2" "$3"
}

# Name duplicates must never make the final codesign step ambiguous.
security() {
    printf '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Local Test Certificate"\n'
    printf '  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Local Test Certificate"\n'
}
set_codesign_overrides 'Local Test Certificate'
[[ "$RESOLVED_SIGNING_IDENTITY" == 'Local Test Certificate' ]]
[[ "$RESOLVED_SIGNING_KEY" == AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA ]]
assert_arg CODE_SIGN_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
set_codesign_overrides '-'
assert_arg CODE_SIGN_IDENTITY=-
if set_codesign_overrides 'Missing Certificate'; then
    echo "ERROR: missing certificate must fail" >&2
    exit 1
fi
[[ -z "$RESOLVED_SIGNING_IDENTITY" && -z "$RESOLVED_SIGNING_KEY" ]]
unfunction security

# The failed package used this combination: self-signed + normal Release.
if configure "SpeechBar Local Code Sign 2026" Release developer; then
    echo "ERROR: a local certificate must not pass as a distribution build" >&2
    exit 1
fi
configure "SpeechBar Local Code Sign 2026" Release local
[[ "$APP_SIGNING_PROFILE" == local ]]
assert_arg OTHER_CODE_SIGN_FLAGS=--timestamp=none
assert_arg CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO

configure "Developer ID Application: Example (TEAM123456)" Release developer
[[ "$APP_SIGNING_PROFILE" == developer ]]
assert_arg OTHER_CODE_SIGN_FLAGS=--timestamp
configure "Apple Development: Example (TEAM123456)" Debug developer
if configure "Apple Development: Example (TEAM123456)" Release developer; then
    echo "ERROR: Developer ID is required for distribution Release" >&2
    exit 1
fi
if configure "-" Release developer; then
    echo "ERROR: ad-hoc builds must explicitly select local signing" >&2
    exit 1
fi
configure "-" Debug local
if configure "SpeechBar Local Code Sign 2026" Release invalid; then
    echo "ERROR: unknown signing profiles must fail" >&2
    exit 1
fi

[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.cs.disable-library-validation' "$ROOT_DIR/Config/SlashVibe.local.entitlements")" == true ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.device.audio-input' "$ROOT_DIR/Config/SlashVibe.local.entitlements")" == true ]]
if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.cs.disable-library-validation' "$ROOT_DIR/Config/SlashVibe.entitlements" >/dev/null 2>&1; then
    echo "ERROR: production entitlements must retain library validation" >&2
    exit 1
fi

# A test run signs itself: a project that names no development team (a clean checkout) is signed ad-hoc, so the app that
# hosts tests builds; a project that names a team keeps its own signing settings.
project_without_team="$(mktemp)"
project_with_team="$(mktemp)"
trap 'rm -f "$project_without_team" "$project_with_team"' EXIT
printf '\t\t\tDEVELOPMENT_TEAM = "";\n' > "$project_without_team"
# The two ways Xcode writes a named team: bare, and quoted.
printf '\t\t\tDEVELOPMENT_TEAM = ABCDE12345;\n\t\t\tDEVELOPMENT_TEAM = "ABCDE12345";\n' > "$project_with_team"
set_test_signing_overrides "$project_without_team"
assert_arg CODE_SIGN_STYLE=Manual
assert_arg CODE_SIGN_IDENTITY=-
assert_arg DEVELOPMENT_TEAM=
[[ "$TEST_SIGNING_DESCRIPTION" == ad-hoc* ]]
set_test_signing_overrides "$project_with_team"
(( ${#CODESIGN_OVERRIDE_ARGS} == 0 ))
[[ "$TEST_SIGNING_DESCRIPTION" == "the project's own settings"* ]]
# No runner takes a signing setting any more: the test run decides for itself.
if grep -q SLASHVIBE_TEST_CODESIGN_IDENTITY "$ROOT_DIR/Scripts/testing/run_tests.sh" "$ROOT_DIR/Scripts/testing/run_single_test.sh"; then
    echo "ERROR: a test runner still reads SLASHVIBE_TEST_CODESIGN_IDENTITY" >&2
    exit 1
fi

echo "PASS: local signing is explicit; distribution signing stays protected"

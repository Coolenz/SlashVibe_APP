#!/bin/zsh
#
# signing.zsh — shared CLI signing helper for build/test scripts.
#
# Why it exists: under the CLI (not the IDE), a category-name identity ("Apple Development") combined with
# DEVELOPMENT_TEAM makes xcodebuild take the team/profile mechanism and fail with
# `No signing certificate "Mac Development" found`. Using the **valid certificate fingerprint** in the keychain
# + CODE_SIGN_STYLE=Manual + an empty DEVELOPMENT_TEAM signs directly;
# TeamIdentifier is embedded in the signature from the certificate's own OU. The Xcode IDE is unaffected and keeps using the project's
# Automatic + DEVELOPMENT_TEAM settings.
#
# Usage (for scripts under Scripts/):
#   source "$(dirname "$0")/lib/signing.zsh"
#   if ! set_codesign_overrides "Apple Development"; then ... exit 1; fi
#   xcodebuild ... "${CODESIGN_OVERRIDE_ARGS[@]}"

resolve_signing_identity_record() {
    security find-identity -v -p codesigning \
        | grep -F "\"$1" | head -1
}

# set_codesign_overrides <identity-prefix|"-">
# Fills the global array CODESIGN_OVERRIDE_ARGS (for assembling xcodebuild command-line arguments).
# Prefix match ("Apple Development" / "Developer ID Application"); takes the full name (for display) and fingerprint
# (for signing, avoiding ambiguity from duplicate names) of the first matching certificate; "-" means ad-hoc.
# With no match and not ad-hoc, returns 1,
# and RESOLVED_SIGNING_IDENTITY is empty.
typeset -ga CODESIGN_OVERRIDE_ARGS
RESOLVED_SIGNING_IDENTITY=""
RESOLVED_SIGNING_KEY=""
set_codesign_overrides() {
    local requested="$1"
    RESOLVED_SIGNING_IDENTITY="$requested"
    RESOLVED_SIGNING_KEY="$requested"
    if [[ "$requested" != "-" ]]; then
        local record
        record="$(resolve_signing_identity_record "$requested")" || {
            RESOLVED_SIGNING_IDENTITY=""
            RESOLVED_SIGNING_KEY=""
            return 1
        }
        RESOLVED_SIGNING_IDENTITY="$(print -r -- "$record" | sed -E 's/^[[:space:]]*[0-9]+\) [A-F0-9]+ "(.*)"$/\1/')"
        RESOLVED_SIGNING_KEY="$(print -r -- "$record" | sed -E 's/^[[:space:]]*[0-9]+\) ([A-F0-9]+) .*/\1/')"
        [[ -n "$record" && ${#RESOLVED_SIGNING_KEY} == 40 ]] || return 1
    fi
    CODESIGN_OVERRIDE_ARGS=(
        CODE_SIGN_STYLE=Manual
        # A fingerprint is unambiguous even with duplicate certificate names.
        "CODE_SIGN_IDENTITY=$RESOLVED_SIGNING_KEY"
        DEVELOPMENT_TEAM=
    )
}

# set_test_signing_overrides <path to project.pbxproj>
# A clean checkout names no development team: team-specific settings are kept out of the repository, so every DEVELOPMENT_TEAM in
# the project is empty and xcodebuild cannot sign the app that hosts tests ("Signing for "SlashVibe" requires a development team").
# Such a project is signed ad-hoc, which is enough to build and launch the app for a test run; hardened runtime is off for it.
# A project that names a team keeps its own signing settings. The choice is named in TEST_SIGNING_DESCRIPTION.
set_test_signing_overrides() {
    CODESIGN_OVERRIDE_ARGS=()
    # Xcode writes a named team without quotes (ABCDE12345;) and an empty one as "".
    if grep -qE '^[[:space:]]*DEVELOPMENT_TEAM = ("[^"]+"|[A-Za-z0-9]+);' "$1"; then
        TEST_SIGNING_DESCRIPTION="the project's own settings (it names a development team)"
        return 0
    fi
    set_codesign_overrides '-'
    TEST_SIGNING_DESCRIPTION="ad-hoc (the project names no development team)"
}

# App-only policy: a self-signed certificate has no Apple TeamIdentifier, so
# hardened library validation cannot load its embedded frameworks. Opt into
# local testing explicitly; never silently weaken the distribution profile.
APP_SIGNING_PROFILE="developer"
set_app_signing_profile() {
    local configuration="$1"
    local profile="$2"
    APP_SIGNING_PROFILE="$profile"
    case "$profile" in
        local)
            CODESIGN_OVERRIDE_ARGS+=(
                OTHER_CODE_SIGN_FLAGS=--timestamp=none
                CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
            )
            ;;
        developer)
            local expected="Apple Development:"
            [[ "$configuration" != "Release" ]] || expected="Developer ID Application:"
            if [[ "$RESOLVED_SIGNING_IDENTITY" != "$expected"* ]]; then
                echo "ERROR: $configuration requires $expected signing. For local testing only, add --local-signing." >&2
                return 1
            fi
            if [[ "$configuration" == "Release" ]]; then
                CODESIGN_OVERRIDE_ARGS+=(OTHER_CODE_SIGN_FLAGS=--timestamp)
            fi
            ;;
        *)
            echo "Unknown app signing profile: $profile" >&2
            return 1
            ;;
    esac
}

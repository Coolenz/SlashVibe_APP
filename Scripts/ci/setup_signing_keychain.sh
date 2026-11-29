#!/bin/zsh
#
# setup_signing_keychain.sh — prepares a temporary signing keychain for one CI build (imports the
# Developer ID Application .p12 and lets codesign use the private key non-interactively). It can also run locally,
# to reproduce the CI signing environment.
#
# Environment variables (provide the .p12 in one of two ways):
#   MACOS_SIGNING_P12           path to the .p12 file
#   MACOS_SIGNING_P12_B64       base64 of the .p12 content (GitHub secret form)
#   MACOS_SIGNING_P12_PASSWORD  .p12 export password (required)
#
# The companion cleanup_signing_keychain.sh tears it down (the finally step in CI).

set -euo pipefail

KEYCHAIN_NAME="slashvibe-ci.keychain-db"
# The runner is a throwaway environment; a local dry-run also tears down on exit; the password is only used to unlock for this session.
KEYCHAIN_PASSWORD="slashvibe-ci-ephemeral"
STATE_FILE="${TMPDIR:-/tmp}/slashvibe-ci-keychain-list.txt"

die() { print "ERROR: $*" >&2; exit 1; }

if [[ -z "${MACOS_SIGNING_P12_PASSWORD:-}" ]]; then
    die "MACOS_SIGNING_P12_PASSWORD is required"
fi

P12_PATH="${MACOS_SIGNING_P12:-}"
if [[ -z "$P12_PATH" ]]; then
    [[ -n "${MACOS_SIGNING_P12_B64:-}" ]] || die "set MACOS_SIGNING_P12 or MACOS_SIGNING_P12_B64"
    P12_PATH="$(mktemp "${TMPDIR:-/tmp}/slashvibe-ci.p12.XXXXXX")"
    print -r -- "$MACOS_SIGNING_P12_B64" | base64 --decode > "$P12_PATH"
fi
[[ -f "$P12_PATH" ]] || die "p12 not found: $P12_PATH"

if security show-keychain-info "$KEYCHAIN_NAME" >/dev/null 2>&1; then
    die "keychain already exists: $KEYCHAIN_NAME (run cleanup_signing_keychain.sh first)"
fi

# Save the current search list; cleanup restores it as-is (a local dry-run leaves no side effects).
security list-keychains -d user | sed 's/^ *"//;s/"$//' | grep -v '^$' > "$STATE_FILE"

security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_NAME"
# Auto-locks after 6 hours; unlock both before and after the import.
security set-keychain-settings -lut 21600 "$KEYCHAIN_NAME"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_NAME"
security import "$P12_PATH" \
    -k "$KEYCHAIN_NAME" \
    -P "$MACOS_SIGNING_P12_PASSWORD" \
    -f pkcs12 \
    -A \
    -T /usr/bin/codesign
# Classic pitfall: without a partition-list, codesign gets errSecInteractionNotAllowed
# (-25293) when fetching the private key, because CI has no UI to show an authorization prompt.
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_NAME"

typeset -a SEARCH_LIST
SEARCH_LIST=("$KEYCHAIN_NAME")
while IFS= read -r kc; do
    SEARCH_LIST+=("$kc")
done < "$STATE_FILE"
security list-keychains -d user -s "${SEARCH_LIST[@]}"

security find-identity -v -p codesigning | grep -F '"Developer ID Application' >/dev/null \
    || die "Developer ID Application identity not present after import — is the right p12 uploaded?"

print "==> Signing keychain ready: $KEYCHAIN_NAME"
security find-identity -v -p codesigning | grep -E 'Developer ID|Apple Development' || true

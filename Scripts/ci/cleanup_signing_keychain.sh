#!/bin/zsh
#
# cleanup_signing_keychain.sh — tears down the temporary keychain created by
# setup_signing_keychain.sh and restores the original search list. Idempotent: passes silently if the keychain does not exist (the finally step in CI).

set -euo pipefail

KEYCHAIN_NAME="slashvibe-ci.keychain-db"
STATE_FILE="${TMPDIR:-/tmp}/slashvibe-ci-keychain-list.txt"

if [[ -f "$STATE_FILE" ]]; then
    typeset -a SEARCH_LIST
    SEARCH_LIST=()
    while IFS= read -r kc; do
        SEARCH_LIST+=("$kc")
    done < "$STATE_FILE"
    if (( ${#SEARCH_LIST[@]} > 0 )); then
        security list-keychains -d user -s "${SEARCH_LIST[@]}" || true
    fi
    rm -f "$STATE_FILE"
fi

if security show-keychain-info "$KEYCHAIN_NAME" >/dev/null 2>&1; then
    security delete-keychain "$KEYCHAIN_NAME"
    print "==> Removed keychain: $KEYCHAIN_NAME"
else
    print "==> No keychain to remove: $KEYCHAIN_NAME"
fi

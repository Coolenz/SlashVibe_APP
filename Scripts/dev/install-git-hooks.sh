#!/bin/zsh
# Point this repository at Scripts/dev/git-hooks (local config only).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
HOOKS_DIR="Scripts/dev/git-hooks"
COMMIT_MSG="$ROOT_DIR/$HOOKS_DIR/commit-msg"

cd "$ROOT_DIR"

if [[ ! -f "$COMMIT_MSG" ]]; then
    echo "error: missing $HOOKS_DIR/commit-msg" >&2
    exit 1
fi

chmod +x "$COMMIT_MSG"
git config core.hooksPath "$HOOKS_DIR"

echo "Configured core.hooksPath=$HOOKS_DIR for this repository."
echo "commit-msg will enforce conventional subjects (see CONTRIBUTING.md)."

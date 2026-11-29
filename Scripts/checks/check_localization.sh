#!/bin/zsh

# Localization key coverage guard: forward-checks every key literal used by
# localization call sites against its catalog table, reverse-checks every
# catalog key for staleness, and validates en values + placeholder parity.
# See check_localization.py for the rule set. Also rejects hard-coded UI strings
# outside the string tables (check_hardcoded_strings.py).

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT_DIR/Scripts/checks/check_localization.py" "$@"
# Copy hardcoded in the UI (not in the copy tables)
python3 "$ROOT_DIR/Scripts/checks/check_hardcoded_strings.py"

#!/bin/zsh

# Per-domain @Test declaration count, printed next to a reference ceiling. A
# report, not a gate (docs/architecture/testing.md "Running"). --report prints
# the table without failing.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT_DIR/Scripts/checks/check_test_budget.py" "$@"

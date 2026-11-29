#!/bin/zsh

# Per-domain test budget guard: @Test declaration counts per domain stay under
# the ceilings in docs/architecture/testing.md "Test boundaries and budgets". --report
# prints the table without failing.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT_DIR/Scripts/checks/check_test_budget.py" "$@"

#!/bin/zsh

# Documentation rules guard: docs/ is checked against docs/governance.md (budget,
# skeleton, flat structure, links; the kind follows the path). --report prints the
# findings without failing.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT_DIR/Scripts/checks/check_docs.py" "$@"

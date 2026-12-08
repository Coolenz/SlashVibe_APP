#!/bin/zsh

# Test placement check: a flat (unit-layer) test file that uses what only the integration layer may use — real time,
# a temporary directory, a socket, a child process, OS event delivery — belongs in `Integration/` under its feature
# folder. --report prints the folders without failing; --list also names each file.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT_DIR/Scripts/checks/check_test_placement.py" "$@"

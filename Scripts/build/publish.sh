#!/bin/zsh
# Durable, non-blocking Developer ID release pipeline. See --help for
# resume instructions.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
exec python3 "$ROOT_DIR/Scripts/build/publish.py" "$@"

#!/bin/zsh

# Single-file length guard: every .swift file under Sources/ must have <=400 non-blank, non-comment effective lines
# (same counting as the ZCode repo max-lines), with the Localization vocabulary tables exempt; split an over-limit file into modules
# or add the file-header `// file-length-exempt: <cohesion reason>`; see check_file_length.py for the criteria.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT_DIR/Scripts/checks/check_file_length.py" "$@"

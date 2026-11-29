#!/bin/zsh

# Stream SlashVibe unified logging (os.Logger) for the desktop app.
#
# All app logs flow through subsystem `com.slashvibe.desktop`; the subsystem
# predicate keeps system noise out. `--level debug` surfaces everything the app
# emits, including debug-level routing details (hardware events, scene
# classification, connection state changes).
#
# Usage:
#   ./Scripts/dev/dev_log.sh [category ...]
# Example:
#   ./Scripts/dev/dev_log.sh              # full stream (all levels)
#   ./Scripts/dev/dev_log.sh voice        # voice pipeline only
#   ./Scripts/dev/dev_log.sh voice auth   # voice + auth
#   ./Scripts/dev/dev_log.sh devicePlugin # device runtime IPC + plugin display
#
# Categories: voice | hardware | agent | display | ui | auth | stats | update | devicePlugin

set -euo pipefail

SUBSYSTEM="com.slashvibe.desktop"

PREDICATE="subsystem == \"$SUBSYSTEM\""
if (( $# >= 1 )); then
    or_parts=()
    for category in "$@"; do
        or_parts+=("category == \"$category\"")
    done
    or_clause="${(j: OR :)or_parts}"
    PREDICATE="$PREDICATE AND ($or_clause)"
fi

# `/usr/bin/log` must be absolute: zsh ships a `log` builtin (login watch) that
# shadows the system CLI in any #!/bin/zsh script and rejects its arguments.
exec /usr/bin/log stream --level debug --predicate "$PREDICATE"

#!/bin/bash
# voice_level.c regression (mirror beam amplitude == firmware mic level), then
# checks the built dylib exports the voice level API when it exists.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
DIR="$ROOT/Scripts/demo/firmware-screen"
OUT="$ROOT/.build/firmware-screen-voice-level-test"
mkdir -p "$OUT"
cc -std=c11 -Wall -Wextra -Werror -O2 -UNDEBUG \
    "$DIR/voice_level_test.c" "$DIR/voice_level.c" -lm -o "$OUT/voice_level_test"
"$OUT/voice_level_test"
DYLIB="$ROOT/.build/firmware-screen/libSlashVibeFirmwareScreen.dylib"
if [[ -f "$DYLIB" ]]; then
    # Capture the full symbol table first: under pipefail, `nm | grep -q` makes nm receive SIGPIPE when grep exits early, causing a false negative.
    exports="$(nm -gU "$DYLIB")"
    for symbol in nm_screen_voice_pcm nm_screen_voice_level_tick nm_screen_voice_pcm_reset; do
        grep -q " _$symbol\$" <<<"$exports" || { echo "FAIL: $DYLIB lacks $symbol" >&2; exit 1; }
    done
    echo "dylib exports voice level API: ok"
fi

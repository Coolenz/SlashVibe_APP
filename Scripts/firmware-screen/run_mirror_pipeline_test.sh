#!/bin/bash
# Builds libSlashVibeFirmwareScreen.dylib (via build_firmware_screen.sh if needed)
# plus the mirror pipeline regression, then runs it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="$ROOT/.build/firmware-tools/bin:$PATH"
if [[ ! -f "$ROOT/.build/firmware-screen/build.ninja" ]]; then
    "$ROOT/Scripts/firmware-screen/build_firmware_screen.sh"
fi
cmake --build "$ROOT/.build/firmware-screen" --target SlashVibeFirmwareScreen SlashVibeFirmwareScreenMirrorPipelineTest -j 6
"$ROOT/.build/firmware-screen/SlashVibeFirmwareScreenMirrorPipelineTest"

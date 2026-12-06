#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CACHE="$ROOT/.build/firmware-deps"
TOOLS="$ROOT/.build/firmware-tools/bin"
SCREEN_REVISION=55e68b592c46b59ceb64df85444fcbc281121bbd
mkdir -p "$CACHE"
if [[ ! -x "$TOOLS/cmake" ]]; then
    python3 -m venv "$ROOT/.build/firmware-tools"
    "$TOOLS/pip" install cmake==4.4.4 ninja==1.13.2
fi
if [[ ! -f "$CACHE/screen-$SCREEN_REVISION/simulator/CMakeLists.txt" ]]; then
    curl -L --fail --max-time 180 "https://api.github.com/repos/SlashVibeTeam/SlashVibe_Screen/tarball/$SCREEN_REVISION" -o "$CACHE/screen.tar.gz"
    mkdir -p "$CACHE/screen-$SCREEN_REVISION"
    tar -xzf "$CACHE/screen.tar.gz" --strip-components=1 -C "$CACHE/screen-$SCREEN_REVISION"
fi
fetch_archive() {
    local name="$1" url="$2" checksum="$3"
    if [[ ! -f "$CACHE/$name/CMakeLists.txt" ]]; then
        curl -L --fail --max-time 180 "$url" -o "$CACHE/$name.tar.gz"
        local actual
        actual="$(shasum -a 256 "$CACHE/$name.tar.gz" | cut -d ' ' -f 1)"
        [[ "$actual" == "$checksum" ]] || { echo "Checksum mismatch: $name" >&2; exit 1; }
        mkdir -p "$CACHE/$name"
        tar -xzf "$CACHE/$name.tar.gz" --strip-components=1 -C "$CACHE/$name"
    fi
}
fetch_archive lvgl https://codeload.github.com/lvgl/lvgl/tar.gz/refs/tags/v9.4.0 932c864de98431b38c5758a87f1de12bbee7b76943b8312bcf13d2f29ac14627
fetch_archive sdl https://codeload.github.com/libsdl-org/SDL/tar.gz/fa24d868ac2f8fd558e4e914c9863411245db8fd d42659685433a84f8b93f6f317a327c6599e190d910081615933abc96c1ebcb6
export PATH="$TOOLS:$PATH"
BUILD="$ROOT/.build/firmware-screen"
SOURCE="$ROOT/Scripts/firmware-screen"
# CMake refuses a build tree whose cache names a different source directory. The cache outlives a move of this
# directory, so a cache from the old location is discarded and the tree is generated again; only the cache goes,
# the fetched sources under .build/firmware-deps stay.
CACHE_FILE="$BUILD/CMakeCache.txt"
if [[ -f "$CACHE_FILE" ]] && ! grep -qx "CMAKE_HOME_DIRECTORY:INTERNAL=$SOURCE" "$CACHE_FILE"; then
    rm -f "$CACHE_FILE"
fi
cmake -S "$SOURCE" -B "$BUILD" -G Ninja \
    -DSLASHVIBE_SCREEN_SOURCE_ROOT="$CACHE/screen-$SCREEN_REVISION" \
    -DSLASHVIBE_LVGL_SOURCE_ROOT="$CACHE/lvgl" \
    -DFETCHCONTENT_SOURCE_DIR_SDL2="$CACHE/sdl" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0
cmake --build "$BUILD" --target SlashVibeFirmwareScreen -j 6

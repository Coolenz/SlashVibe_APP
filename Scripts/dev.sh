#!/bin/zsh
# Stable local onboarding entry point. LaunchServices owns TCC attribution.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DIR="$ROOT_DIR/.build/xcode-derived-data"
BUILT_APP_DIR="$DERIVED_DIR/Build/Products/Debug/SlashVibe.app"
APP_DIR="/Applications/SlashVibe.app"
HOT_RELOAD=0
if [[ "${1:-}" == "--hot" ]]; then
    HOT_RELOAD=1
    DERIVED_DIR="$ROOT_DIR/.build/hot-ui-derived"
    BUILT_APP_DIR="$DERIVED_DIR/Build/Products/Debug/SlashVibe.app"
    [[ -f /Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle/Contents/Info.plist ]] || {
        print -u2 'Install InjectionIII into /Applications first; see docs/modules/SlashVibeApp/debug-ui-hot-reload.md.'
        exit 1
    }
fi
typeset -a hot_build_args
hot_build_args=()
if (( HOT_RELOAD )); then
    hot_build_args+=(CODE_SIGN_ENTITLEMENTS=Config/SlashVibe.debug.entitlements)
fi
if pgrep -x SlashVibeApp >/dev/null; then
    print -u2 'Quit SlashVibe first, then run this command, to avoid an old process taking over launch or caching permission state.'
    exit 1
fi
source "$ROOT_DIR/Scripts/lib/signing.zsh"
if ! set_codesign_overrides "${SIGNING_IDENTITY:-Apple Development}"; then
    print -u2 'No usable development signing certificate found; not falling back to ad-hoc, to avoid losing system permissions again.'
    print -u2 'In Xcode → Settings → Accounts → your team → Manage Certificates, create an Apple Development certificate, or import a team certificate that includes the private key.'
    exit 1
fi
if [[ "$RESOLVED_SIGNING_KEY" == "-" ]]; then
    print -u2 'Explicitly using ad-hoc test signing: system permissions are not guaranteed to be reused after recompiling.'
fi
if (( HOT_RELOAD )); then
    HOT_BUILD_LOG="$DERIVED_DIR/hot-ui-build.log"
    /bin/mkdir -p "$DERIVED_DIR"
fi
typeset -a build_command
build_command=(xcodebuild -project "$ROOT_DIR/SlashVibe.xcodeproj" -scheme SlashVibe
    -configuration Debug -destination 'platform=macOS,arch=arm64'
    -derivedDataPath "$DERIVED_DIR" "${CODESIGN_OVERRIDE_ARGS[@]}" "${hot_build_args[@]}" build)
if (( HOT_RELOAD )); then
    "${build_command[@]}" 2>&1 | /usr/bin/tee "$HOT_BUILD_LOG"
else
    "${build_command[@]}"
fi
if (( HOT_RELOAD )); then
    python3 "$ROOT_DIR/Scripts/capture_hot_ui_commands.py" "$HOT_BUILD_LOG" "$DERIVED_DIR"
fi
[[ -d "$BUILT_APP_DIR" ]] || { print -u2 "Development app does not exist: $BUILT_APP_DIR"; exit 1; }
/usr/bin/codesign --verify --deep --strict "$BUILT_APP_DIR"
# One installed development App. Old bundles go to Trash, never remain launch targets.
LSREGISTER='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
APP_TRASH_DIR="$HOME/.Trash/SlashVibe-old-apps-$(date +%Y%m%d-%H%M%S)"
/bin/mkdir -p "$APP_TRASH_DIR"
if [[ -e "$APP_DIR" ]]; then
    "$LSREGISTER" -u "$APP_DIR"
    /bin/mv "$APP_DIR" "$APP_TRASH_DIR/SlashVibe-previous-installed.app"
fi
/usr/bin/ditto "$BUILT_APP_DIR" "$APP_DIR"
/usr/bin/codesign --verify --deep --strict "$APP_DIR"
"$LSREGISTER" -u "$BUILT_APP_DIR"
"$LSREGISTER" -f "$APP_DIR"
# Compiler commands and intermediate products stay available for hot injection.
# The executable build copy is retired to prevent opening the wrong App.
/bin/mv "$BUILT_APP_DIR" "$APP_TRASH_DIR/SlashVibe-build-copy.app"
if [[ "${SLASHVIBE_RESET_TCC:-0}" == "1" ]]; then
    /usr/bin/tccutil reset All com.slashvibe.desktop
    /usr/bin/defaults write com.slashvibe.desktop onboarding.accessibilityPrompted -bool false
    /usr/bin/defaults write com.slashvibe.desktop permissions.accessibility.promptRequested -bool false
    print 'Debug build finished, permissions reset as requested; launching. This command ends when the app quits.'
else
    print 'Debug build finished, permissions and language settings not reset; launching. This command ends when the app quits.'
fi
# Do not execute Contents/MacOS/SlashVibeApp directly: TCC can attribute its
# microphone request to DevManager/Terminal, whose audio entitlement is absent.
# Keep the real onboarding gate intact during ordinary development. UI previews
# retain user completion. Onboarding visual previews separately keep runtime inert;
# resetting completion here would silently disable hooks in the normal App.
# Explicit onboarding reruns retain the saved tutorial checkpoint.
if [[ "${SLASHVIBE_RERUN_ONBOARDING:-0}" == "1" ]]; then
    /usr/bin/defaults write com.slashvibe.desktop onboarding.completed -bool false
fi
typeset -a preview_args
preview_args=()
if (( HOT_RELOAD )); then
    # InjectionIII's standalone watcher skips hidden paths (including .codex/worktrees).
    # Use the official menu-bar server, which accepts the isolated checkout path.
    /usr/bin/open -a /Applications/InjectionIII.app --args -projectFile "$ROOT_DIR/SlashVibe.xcodeproj"
    # A bounded local readiness check; do not start the injection client before its server.
    integer ready=0
    for attempt in {1..40}; do
        if /usr/sbin/lsof -n -iTCP:8898 -sTCP:LISTEN 2>/dev/null | /usr/bin/grep -q Injection; then
            ready=1
            break
        fi
        /bin/sleep 0.25
    done
    (( ready )) || { print -u2 'InjectionIII service not ready; app not launched.'; exit 1; }
    preview_args+=(--env "SLASHVIBE_UI_HOT_RELOAD=1"
        --env "INJECTION_DIRECTORIES=$ROOT_DIR/Sources/SlashVibeApp"
        --env "INJECTION_DERIVED_DATA=${DERIVED_DIR:h}"
        --env "INJECTION_PROJECT_ROOT=$ROOT_DIR"
        --env "INJECTION_STANDALONE=1")
fi
if [[ -n "${SLASHVIBE_UI_PREVIEW:-}" ]]; then
    preview_args+=(--env "SLASHVIBE_UI_PREVIEW=$SLASHVIBE_UI_PREVIEW")
fi
if [[ -n "${SLASHVIBE_ONBOARDING_PREVIEW:-}" ]]; then
    preview_args+=(--env "SLASHVIBE_ONBOARDING_PREVIEW=$SLASHVIBE_ONBOARDING_PREVIEW")
fi
exec /usr/bin/open -W -n "$APP_DIR" "${preview_args[@]}"

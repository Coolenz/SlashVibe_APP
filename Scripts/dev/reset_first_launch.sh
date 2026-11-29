#!/bin/zsh

# Reset SlashVibe to a fresh-install state, for first-launch testing.
#
# Removes every piece of app-persisted state inventoried in
# docs/modules/SlashVibeApp/persistent-state.md:
#   1. UserDefaults domain `com.slashvibe.desktop`
#      (onboarding gates, auth tokens, TCC prompt flag, all settings keys),
#      plus the legacy `com.slashvibe.desktop.local` domain from the
#      self-signing era (deleted, never migrated).
#   2. Application Support dirs: `SlashVibe/` (sqlite, dictation WAVs,
#      hook relay + manifest, sockets, runtime locks) and legacy `StartUpSpeechBar/`;
#      plus `~/.slashvibe/plugin-configs/` (host-managed plugin configs) and
#      `~/.slashvibe/plugin-state.json` (which plugins the user disabled).
#      The user-dropped `~/.slashvibe/plugins/` is user content and is
#      deliberately preserved — remove it manually for an empty plugins page.
#      After a reset every installed plugin starts with the app (default enabled).
#   3. WebKit persistent store + caches + HTTPStorages for the bundle id.
#   4. SlashVibe-managed hook entries in third-party configs
#      (`~/.claude/settings.json`, `~/.codex/hooks.json`),
#      marker-based so third-party hooks are preserved — mirrors the app's
#      HookConfigInstaller.uninstallConfig. `~/.codex/config.toml` is left
#      untouched (`hooks = true` and stale trust entries are inert without
#      hook entries; the app's per-provider toggle is the authoritative uninstall).
#   5. Keychain: speech API keys left by older versions (the custom speech
#      adapter and removed speech protocols; generic passwords, service
#      `com.slashvibe.desktop`, account `speech.custom.<protocol>.apiKey`).
#      Speech recognition plugins keep their keys in plugin-configs instead.
#   6. Optional: TCC permission resets via `tccutil` (--tcc).
#
# A running app rewrites its defaults on exit, so the script refuses to run
# while SlashVibeApp is alive.
#
# Usage:
#   ./Scripts/dev/reset_first_launch.sh [--snapshot <path>] [--tcc] [--dry-run]
#
#   --snapshot <path>  Export the current defaults domain to a plist before
#                      deleting it. Restore later with
#                      `defaults import com.slashvibe.desktop <path>`
#                      to test the upgrade path (old defaults + new build).
#   --tcc              Also reset TCC permissions (Accessibility / Microphone /
#                      ScreenCapture / ListenEvent) via tccutil, scoped to the
#                      app's bundle id. A tccutil reset WITHOUT a bundle id
#                      resets that permission machine-wide — never strip it.
#   --dry-run          Print every action without executing anything.
#
# Test matrix this enables: fresh first launch (onboarding, TCC prompts, login)
# → second launch (gates stay closed) → upgrade (restore snapshot, launch new build).
# For full-Gatekeeper realism use the `Scripts/build/build_dmg.sh` artifact, not Xcode Run.

set -euo pipefail

BUNDLE_ID="com.slashvibe.desktop"
# Self-signing-era domain (pre Developer ID). No migration exists by design;
# reset also wipes it so first-launch simulation covers machines that ran
# old builds.
LEGACY_BUNDLE_IDS=(com.slashvibe.desktop.local)
ALL_BUNDLE_IDS=("$BUNDLE_ID" "${LEGACY_BUNDLE_IDS[@]}")
APP_PROCESS="SlashVibeApp"
TCC_SERVICES=(Accessibility Microphone ScreenCapture ListenEvent)

DRY_RUN=0
RESET_TCC=0
SNAPSHOT_PATH=""

info()  { print "==> $*"; }
warn()  { print "WARN: $*" >&2; }
die()   { print "ERROR: $*" >&2; exit 1; }

# Prints the header comment block. zsh sets $0 to the function name inside
# functions, so the script path must be passed in as an argument.
usage() { awk 'NR==1{next} /^$/{if (started) exit; next} /^#/{started=1; sub(/^# ?/,""); print; next} {exit}' "$1"; }

while (( $# > 0 )); do
    case "$1" in
        --snapshot)
            [[ -n "${2:-}" ]] || die "--snapshot requires a file path"
            SNAPSHOT_PATH="$2"; shift 2 ;;
        --tcc)      RESET_TCC=1; shift ;;
        --dry-run)  DRY_RUN=1; shift ;;
        -h|--help)  usage "$0"; exit 0 ;;
        *)          die "unknown argument: $1 (see --help)" ;;
    esac
done

# --- 0. preconditions -------------------------------------------------------

if /usr/bin/pgrep -x "$APP_PROCESS" >/dev/null 2>&1; then
    if (( DRY_RUN )); then
        warn "SlashVibe is running; a real run would abort here (quit it first)."
    else
        die "SlashVibe is running (process '$APP_PROCESS'). Quit it first — a running app rewrites its defaults on exit."
    fi
fi

# --- 1. optional defaults snapshot (for upgrade-path testing) ---------------

if [[ -n "$SNAPSHOT_PATH" ]]; then
    if defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
        if (( DRY_RUN )); then
            info "would export defaults domain to: $SNAPSHOT_PATH"
        else
            mkdir -p "$(dirname "$SNAPSHOT_PATH")"
            defaults export "$BUNDLE_ID" "$SNAPSHOT_PATH"
            info "defaults snapshot saved: $SNAPSHOT_PATH"
            info "  restore later with: defaults import $BUNDLE_ID $SNAPSHOT_PATH"
        fi
    else
        warn "no defaults domain to snapshot; skipping snapshot"
    fi
fi

# --- 2. SlashVibe hook entries in third-party configs -----------------------
# Python mirrors HookConfigInstaller.uninstallConfig: drop every hook whose
# command contains the `# slashvibe-` marker namespace, keep third-party hooks,
# drop emptied events / the emptied `hooks` key. Files that fail to parse are
# left untouched. Timestamped backup before any write.

TS="$(date +%Y%m%d-%H%M%S)"
HOOK_CONFIGS=(
    "$HOME/.claude/settings.json"
    "$HOME/.codex/hooks.json"
)
info "sanitizing SlashVibe hooks in third-party configs"
python3 - "$( (( DRY_RUN )) && print -- --dry-run || print -- --apply)" "$TS" "${HOOK_CONFIGS[@]}" <<'PY'
import base64, json, os, shutil, sys

MARKER = "# slashvibe-"
STATUSLINE_MARKER = "# slashvibe-claude-statusline-v1:"
dry_run = sys.argv[1] == "--dry-run"
timestamp = sys.argv[2]
paths = sys.argv[3:]

def has_marker(entry):
    return isinstance(entry, dict) and MARKER in str(entry.get("command", ""))

def sanitize_hooks(hooks):
    if not isinstance(hooks, dict):
        return hooks, False
    new, changed = {}, False
    for event, entries in hooks.items():
        if not isinstance(entries, list):
            new[event] = entries
            continue
        kept = []
        for entry in entries:
            if isinstance(entry, dict) and isinstance(entry.get("hooks"), list):
                inner = [h for h in entry["hooks"] if not has_marker(h)]
                if len(inner) != len(entry["hooks"]):
                    changed = True
                if inner:
                    cleaned = dict(entry)
                    cleaned["hooks"] = inner
                    kept.append(cleaned)
            elif has_marker(entry):
                changed = True
            else:
                kept.append(entry)
        if kept:
            new[event] = kept
        elif entries:
            changed = True
    return new, changed

for path in paths:
    if not os.path.isfile(path):
        print(f"  skip (absent): {path}")
        continue
    try:
        with open(path, "r", encoding="utf-8") as f:
            root = json.load(f)
    except Exception as exc:
        print(f"  WARN not valid JSON, left untouched: {path} ({exc})")
        continue
    if not isinstance(root, dict):
        print(f"  not a settings object: {path}")
        continue
    new_hooks, changed = sanitize_hooks(root.get("hooks", {}))
    new_root = dict(root)
    statusline = root.get("statusLine")
    command = statusline.get("command", "") if isinstance(statusline, dict) else ""
    if isinstance(command, str) and command.startswith(STATUSLINE_MARKER):
        try:
            encoded = command.split("\n", 1)[0][len(STATUSLINE_MARKER):]
            original = json.loads(base64.b64decode(encoded, validate=True))["original"]
        except (ValueError, KeyError, TypeError) as exc:
            print(f"  WARN invalid managed statusLine, left untouched: {path} ({exc})")
            continue
        if original is None:
            new_root.pop("statusLine", None)
        else:
            new_root["statusLine"] = original
        changed = True
    if not changed:
        print(f"  already clean: {path}")
        continue
    new_root.pop("hooks", None)
    if new_hooks:
        new_root["hooks"] = new_hooks
    backup = f"{path}.slashvibe-reset-{timestamp}.bak"
    print(f"  sanitize: {path}")
    print(f"    backup -> {backup}")
    if dry_run:
        print("    (dry-run: no changes written)")
        continue
    shutil.copy2(path, backup)
    if new_root:
        with open(path, "w", encoding="utf-8") as f:
            json.dump(new_root, f, indent=2, sort_keys=True)
            f.write("\n")
    else:
        os.remove(path)
        print("    file only contained SlashVibe hooks -> removed")
print("  note: ~/.codex/config.toml left untouched (inert without hook entries)")
PY

# --- 3. defaults domains ------------------------------------------------------

for domain in "${ALL_BUNDLE_IDS[@]}"; do
    if (( DRY_RUN )); then
        info "would run: defaults delete $domain"
    else
        if defaults delete "$domain" 2>/dev/null; then
            info "defaults domain deleted: $domain"
        else
            info "defaults domain already absent: $domain"
        fi
    fi
done

# --- 3b. keychain ------------------------------------------------------------
# Recognition API keys left by older versions: adapter-path settings (local-command) and the removed platform protocol. The recognition plugin's keys
# live in the plugin-managed config; the app no longer reads these entries and does not proactively delete them, so they are cleared only here. macOS may show a dialog asking to confirm deletion.

for speech_protocol in local-command openai-compatible elevenlabs-scribe deepgram; do
    account="speech.custom.$speech_protocol.apiKey"
    if (( DRY_RUN )); then
        info "would run: security delete-generic-password -s com.slashvibe.desktop -a $account"
    elif security delete-generic-password -s com.slashvibe.desktop -a "$account" >/dev/null 2>&1; then
        info "keychain item deleted: $account"
    else
        info "keychain item already absent: $account"
    fi
done

# --- 4. on-disk state --------------------------------------------------------

RESET_PATHS=(
    "$HOME/Library/Application Support/SlashVibe"
    "$HOME/Library/Application Support/StartUpSpeechBar"
    "$HOME/Library/Caches/SlashVibe"
    "$HOME/.slashvibe/plugin-configs"
    "$HOME/.slashvibe/plugin-state.json"
)
for domain in "${ALL_BUNDLE_IDS[@]}"; do
    RESET_PATHS+=(
        "$HOME/Library/WebKit/$domain"
        "$HOME/Library/Caches/$domain"
        "$HOME/Library/Saved Application State/$domain.savedState"
    )
    for p in "$HOME/Library/HTTPStorages/$domain"*(N); do
        RESET_PATHS+=("$p")
    done
done

for p in "${RESET_PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    if (( DRY_RUN )); then
        info "would remove: $p"
    else
        rm -rf "$p"
        info "removed: $p"
    fi
done

# --- 5. optional TCC reset ----------------------------------------------------

if (( RESET_TCC )); then
    for svc in "${TCC_SERVICES[@]}"; do
        for domain in "${ALL_BUNDLE_IDS[@]}"; do
            if (( DRY_RUN )); then
                info "would run: tccutil reset $svc $domain"
            else
                if /usr/bin/tccutil reset "$svc" "$domain" >/dev/null 2>&1; then
                    info "tccutil reset $svc $domain ok"
                else
                    warn "tccutil reset $svc $domain failed — verify in System Settings > Privacy & Security"
                fi
            fi
        done
    done
    info "reminder: verify System Settings > Privacy & Security afterwards. Stale TCC entries from bare-binary dev runs (shown as the executable name, e.g. 'SlashVibeApp') are not covered by targeted resets."
fi

# --- 6. verify + next steps ---------------------------------------------------

print ""
if (( DRY_RUN )); then
    info "dry-run complete; nothing was modified."
else
    if defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
        warn "defaults domain still present after reset"
    else
        info "verified: defaults domain gone"
    fi
    info "next: launch SlashVibe for a true first run (onboarding, TCC prompts, login)."
    info "  second launch: gates must stay closed."
    if [[ -n "$SNAPSHOT_PATH" ]]; then
        info "  upgrade path: defaults import $BUNDLE_ID $SNAPSHOT_PATH, then launch."
    fi
fi

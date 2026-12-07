#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

# Swift import line variants: plain import, indented import (inside #if), @_exported / @testable,
# import struct|class|enum|protocol|typealias|func|let|var.
IMPORT_RE='^[[:space:]]*(@_exported[[:space:]]+|@testable[[:space:]]+)?import[[:space:]]+'

# Exception format: Layer|relative path|allowed import module.
# When adding an allowed exception, you must also update section 10 of docs/architecture/layer-guidance.md.
ALLOWED=(
  # User-space IOKit access for pixel-frame vendor bulk lives only in this file (interface enumeration + bulk write);
  # all other Core code goes through the PluginDisplayBulkConnection port.
  "SlashVibeDeviceRuntimeCore|DevicePlugins/IOKitPluginDisplayBulkVendorPipe.swift|IOKit"
  "SlashVibeDeviceRuntimeCore|DevicePlugins/IOKitPluginDisplayBulkVendorPipe.swift|IOKit.usb"
  # User-space IOKit access for CDC serial discovery lives only in this file (serial node enumeration + USB identity tracing).
  "SlashVibeDeviceRuntimeCore|Transport/IOKitSerialPortEnumerator.swift|IOKit"
)

is_allowed() {
  local entry="$1" allowed
  for allowed in "${ALLOWED[@]:-}"; do
    [[ "$allowed" == "$entry" ]] && return 0
  done
  return 1
}

module_is_in() {
  local module="$1"; shift
  local candidate
  for candidate in "$@"; do
    [[ "$module" == "$candidate" ]] && return 0
  done
  return 1
}

violations=0

report_violation() {
  local layer="$1" rel="$2" module="$3"
  echo "layer boundary violation: Sources/$layer/$rel imports $module" >&2
  violations=$((violations + 1))
}

check_layer() {
  local layer="$1" mode="$2" dir="$3"; shift 3
  local modules=("$@")
  local line file rel module

  if [[ ! -d "$dir" ]]; then
    echo "layer boundary violation: configured source directory does not exist: $dir" >&2
    violations=$((violations + 1))
    return
  fi

  while IFS= read -r line; do
    if [[ "$line" =~ ^([^:]+):([0-9]+):[[:space:]]*(@_exported[[:space:]]+|@testable[[:space:]]+)?import[[:space:]]+(struct[[:space:]]+|class[[:space:]]+|enum[[:space:]]+|protocol[[:space:]]+|typealias[[:space:]]+|func[[:space:]]+|let[[:space:]]+|var[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*).*$ ]]; then
      file="${BASH_REMATCH[1]}"
      rel="${file#"$dir"/}"
      module="${BASH_REMATCH[5]}"
    else
      continue
    fi

    case "$mode" in
      allow)
        if ! module_is_in "$module" "${modules[@]}"; then
          is_allowed "$layer|$rel|$module" || report_violation "$layer" "$rel" "$module"
        fi
        ;;
      deny)
        if module_is_in "$module" "${modules[@]}"; then
          is_allowed "$layer|$rel|$module" || report_violation "$layer" "$rel" "$module"
        fi
        ;;
      *)
        echo "unsupported layer mode: $mode" >&2
        exit 1
        ;;
    esac
  done < <(grep -REn "$IMPORT_RE" "$dir" --include='*.swift' 2>/dev/null || true)
}

check_pbxproj_target_deps() {
  local pbxproj="$1"
  python3 - "$pbxproj" <<'PY'
import re
import sys
from pathlib import Path

pbxproj = Path(sys.argv[1])
text = pbxproj.read_text()
blocks = {}
lines = text.splitlines()
i = 0
n = len(lines)

while i < n:
    m = re.match(r'^\s*([A-F0-9]{24,}) /\*([^*]+)\*/ = \{$', lines[i])
    if not m:
        i += 1
        continue
    bid = m.group(1)
    j = i + 1
    body = [lines[i]]
    while j < n and not re.match(r'^\s*\};\s*$', lines[j]):
        body.append(lines[j])
        j += 1
    if j < n:
        body.append(lines[j])
    blocks[bid] = "\n".join(body)
    i = j + 1

app_target = None
for bid, body in blocks.items():
    if re.search(r'isa = PBXNativeTarget;', body) and re.search(r'name = SlashVibeApplication;', body):
        app_target = bid
        break

if app_target is None:
    print("layer boundary violation: SlashVibeApplication target not found in project.pbxproj", file=sys.stderr)
    sys.exit(1)

body = blocks[app_target]
violations = 0

dep_match = re.search(r'dependencies = \(([^)]*)\);', body)
if dep_match:
    for dep_id in re.findall(r'([A-F0-9]+) /\* PBXTargetDependency \*/', dep_match.group(1)):
        dep_body = blocks.get(dep_id, "")
        if re.search(r'target = [A-F0-9]+ /\* SlashVibeInfrastructure \*/', dep_body):
            print("layer boundary violation: SlashVibeApplication target depends on SlashVibeInfrastructure", file=sys.stderr)
            violations += 1

framework_phase = None
phase_match = re.search(r'buildPhases = \(([^)]*)\);', body)
if phase_match:
    phase_id = re.search(r'([A-F0-9]+) /\* Frameworks \*/', phase_match.group(1))
    if phase_id:
        framework_phase = phase_id.group(1)

if framework_phase:
    phase_body = blocks.get(framework_phase, "")
    if re.search(r'SlashVibeInfrastructure\.framework in Frameworks', phase_body):
        print("layer boundary violation: SlashVibeApplication links SlashVibeInfrastructure.framework", file=sys.stderr)
        violations += 1

sys.exit(1 if violations else 0)
PY
}

# ── UserDefaults preference hygiene ──
# Registries: Sources/SlashVibeApp/Stores/AppPreferenceKeys.swift (App layer) and
# Sources/SlashVibeInfrastructure/Storage/InfrastructureStorageKeys.swift (Infrastructure adapters).
# 1. `.standard` (including UserDefaults.standard) is allowed only where the app's preference store is chosen —
#    `SlashVibeApp/Composition/AppPreferenceStore.swift` — and in the allowlist below; everything else is injected that store;
# 2. `UserDefaults(suiteName:)` is a test-only technique (Tests/SlashVibeTests/Support/EphemeralDefaults.swift)
#    and is forbidden in Sources/, except in `AppPreferenceStore`, inside `#if DEBUG`: the end-to-end run names a
#    disposable preferences domain there, and a release build must never read that variable.
DEFAULTS_STANDARD_ALLOWLIST=(
  "SlashVibeApp/Composition/AppPreferenceStore.swift"
  "SlashVibeInfrastructure/HostEnvironment/AccessibilityPermissionManager.swift"
)
DEFAULTS_SUITE_ALLOWLIST=(
  "SlashVibeApp/Composition/AppPreferenceStore.swift"
)

defaults_standard_is_allowed() {
  local rel="$1" entry
  for entry in "${DEFAULTS_STANDARD_ALLOWLIST[@]}"; do
    [[ "$rel" == "$entry"* ]] && return 0
  done
  return 1
}

defaults_suite_is_allowed() {
  local rel="$1" file="$2" entry line_no open close
  for entry in "${DEFAULTS_SUITE_ALLOWLIST[@]}"; do
    [[ "$rel" == "$entry"* ]] || continue
    # The suite creation must sit inside `#if DEBUG` … `#endif`: a release build never opens the debug domain.
    line_no=$(grep -n 'UserDefaults\(\.init\)\?(suiteName:' "$file" | head -1 | cut -d: -f1)
    [[ -n "$line_no" ]] || return 1
    open=$(head -n "$line_no" "$file" | grep -n '^ *#if DEBUG' | tail -1 | cut -d: -f1)
    [[ -n "$open" ]] || return 1
    close=$(tail -n +"$open" "$file" | grep -n '^ *#endif' | head -1 | cut -d: -f1)
    [[ -n "$close" && $(( open + close - 1 )) -ge $line_no ]] || return 1
    return 0
  done
  return 1
}

check_defaults_hygiene() {
  local dir="$1" line file rel
  local suite_re='UserDefaults(\.init)?\(suiteName:'
  if [[ ! -d "$dir" ]]; then
    echo "defaults hygiene violation: configured source directory does not exist: $dir" >&2
    violations=$((violations + 1))
    return
  fi

  while IFS= read -r line; do
    file="${line%%:*}"
    rel="${file#"$dir"/}"

    if [[ "$line" =~ $suite_re ]]; then
      if ! defaults_suite_is_allowed "$rel" "$file"; then
        echo "defaults hygiene violation: Sources/$rel creates a UserDefaults suite (test-only technique; the one exception is AppPreferenceStore inside #if DEBUG)" >&2
        violations=$((violations + 1))
      fi
    elif [[ "$line" =~ \.standard ]]; then
      if ! defaults_standard_is_allowed "$rel"; then
        echo "defaults hygiene violation: Sources/$rel references .standard outside the app's preference store (AppPreferenceStore)" >&2
        violations=$((violations + 1))
      fi
    fi
  done < <(grep -REn '\.standard\b|UserDefaults(\.init)?\(suiteName:' "$dir" --include='*.swift' 2>/dev/null || true)
}

# ── Device runtime reference surface on the test side ──
# SlashVibeDeviceRuntimeCore may be imported only by device-side tests (Tests/SlashVibeTests/Device,
# Tests/SlashVibeLogicTests/Device); host app tests depend only on SlashVibeDomain and
# SlashVibeDeviceProtocols, with no exceptions. When changing this boundary, also update
# section 10 of docs/architecture/layer-guidance.md.
DEVICE_RUNTIME_CORE_TEST_ROOTS=(
  "SlashVibeTests/Device/"
  "SlashVibeLogicTests/Device/"
)

check_device_runtime_core_test_imports() {
  local dir="$1" line file rel root
  while IFS= read -r line; do
    file="${line%%:*}"
    rel="${file#"$dir"/}"
    for root in "${DEVICE_RUNTIME_CORE_TEST_ROOTS[@]}"; do
      [[ "$rel" == "$root"* ]] && continue 2
    done
    echo "device runtime boundary violation: Tests/$rel imports SlashVibeDeviceRuntimeCore (host tests depend on SlashVibeDomain ∪ SlashVibeDeviceProtocols only)" >&2
    violations=$((violations + 1))
  done < <(grep -REn '^[[:space:]]*(@_exported[[:space:]]+|@testable[[:space:]]+)?import[[:space:]]+(struct[[:space:]]+|class[[:space:]]+|enum[[:space:]]+|protocol[[:space:]]+|typealias[[:space:]]+|func[[:space:]]+|let[[:space:]]+|var[[:space:]]+)?SlashVibeDeviceRuntimeCore\b' "$dir" --include='*.swift' 2>/dev/null || true)
}

check_layer SlashVibeDomain allow "$ROOT_DIR/Sources/SlashVibeDomain" Foundation
check_layer SlashVibeDeviceProtocols allow "$ROOT_DIR/Sources/SlashVibeDeviceProtocols" Foundation SlashVibeDomain
check_layer SlashVibeDeviceClient allow "$ROOT_DIR/Sources/SlashVibeDeviceClient" Foundation SlashVibeDomain SlashVibeDeviceProtocols CryptoKit Darwin OSLog
check_layer SlashVibeDeviceBridge allow "$ROOT_DIR/Sources/SlashVibeDeviceBridge" Foundation Darwin
check_layer SlashVibeDeviceRuntimeCore allow "$ROOT_DIR/Sources/SlashVibeDeviceRuntimeCore" Foundation SlashVibeDomain SlashVibeDeviceProtocols OSLog CryptoKit Darwin AppKit CoreGraphics
check_layer SlashVibeDeviceRuntime allow "$ROOT_DIR/Sources/SlashVibeDeviceRuntime" Foundation SlashVibeDeviceRuntimeCore SlashVibeDomain SlashVibeDeviceProtocols
check_layer SlashVibeAgentBridge allow "$ROOT_DIR/Sources/SlashVibeAgentBridge" Foundation Darwin
check_layer SlashVibeInfrastructure deny "$ROOT_DIR/Sources/SlashVibeInfrastructure" SlashVibeApplication SlashVibeApp SlashVibeAgentBridge SlashVibeDeviceRuntimeCore SlashVibeDeviceClient
check_layer SlashVibeApplication allow "$ROOT_DIR/Sources/SlashVibeApplication" Foundation Combine SlashVibeDomain SlashVibeDeviceProtocols
check_layer SlashVibeApp deny "$ROOT_DIR/Sources/SlashVibeApp" SlashVibeDeviceRuntimeCore
check_pbxproj_target_deps "$ROOT_DIR/SlashVibe.xcodeproj/project.pbxproj"
check_defaults_hygiene "$ROOT_DIR/Sources"
check_device_runtime_core_test_imports "$ROOT_DIR/Tests"

if [[ "$violations" -gt 0 ]]; then
  echo "Found $violations layer boundary violation(s)." >&2
  echo "Update docs/architecture/layer-guidance.md allowlist and re-run if this is an approved exception." >&2
  exit 1
fi

echo "Layer boundary check passed (all violations are allowlisted)."

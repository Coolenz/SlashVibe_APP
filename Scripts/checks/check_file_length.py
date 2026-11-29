#!/usr/bin/env python3
"""Single-file length guard.

Enforces an effective-line budget on production Swift sources: every file
under Sources/ (except Localization word tables) may carry at most LIMIT
non-blank, non-comment lines — the same metric oxlint's `max-lines` uses
with skipBlankLines + skipComments. Counting is line-level approximation:
string literals are not lexed, so a `//`-leading line inside a multiline
string is miscounted as a comment (rare; the limit leaves that much slack).

A file over the limit must either be split, or carry a header marker with a
cohesion reason (must appear within the first MARKER_HEADER_LINES lines):

    // file-length-exempt: <reason>

Criteria (split or exempt) — an exemption reason must argue "why splitting is worse":
  Should split — one file holds multiple primary types; mixes two concerns/layers;
         // MARK: sections share no private state with each other (a natural seam to split on).
  May exempt — a single highly cohesive type where splitting would have to expose internal state or create parallel duplicate logic;
           declarative tables (vocabulary entries, exhaustive mappings); splitting would widen concurrency/lifecycle boundaries.

Files in LEGACY_INVENTORY predate the rule. The list only shrinks: touching
such a file means splitting it or adding the marker above, then removing the
entry here. New over-limit files must never be added to the inventory.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SCAN_DIR = ROOT / "Sources"

LIMIT = 400
MARKER_HEADER_LINES = 5
MARKER = re.compile(r"^//\s*file-length-exempt:\s*(.*)$")

# The vocabulary table files are pure key declarations (the Swift side of the L10n tables); splitting is meaningless.
EXEMPT_DIRS = [
    SCAN_DIR / "SlashVibeApp/Localization",
]

# Existing files that already exceeded the limit before the rule was introduced. The list only shrinks: when touching one, split it or add an exemption marker and remove it from here;
# new over-limit files must not be added.
LEGACY_INVENTORY: frozenset[str] = frozenset({
    "Sources/SlashVibeApp/Composition/AgentComposition.swift",
    "Sources/SlashVibeApp/Composition/AppDependencies.swift",
    "Sources/SlashVibeApp/Features/Dictionary/DictionaryImportOverlayView.swift",
    "Sources/SlashVibeApp/Features/Dictionary/DictionaryPageView.swift",
    "Sources/SlashVibeApp/Features/Onboarding/OnboardingFlowView.swift",
    "Sources/SlashVibeApp/Features/Plugins/PluginsPageView.swift",
    "Sources/SlashVibeApp/Features/Records/RecordsPageView.swift",
    "Sources/SlashVibeApp/Features/Settings/Keymap/SettingsButtonsChapter.swift",
    "Sources/SlashVibeApp/Features/Settings/SettingsContinuousView.swift",
    "Sources/SlashVibeApp/Overlays/AgentIsland/AgentIslandModel.swift",
    "Sources/SlashVibeApp/Overlays/AgentIsland/IslandSessionCard.swift",
    "Sources/SlashVibeApplication/DevicePlugins/DevicePluginCoordinator.swift",
    "Sources/SlashVibeApplication/DevicePlugins/DevicePluginDisplayCoordinator.swift",
    "Sources/SlashVibeApplication/DevicePlugins/DevicePluginProcessCoordinator.swift",
    "Sources/SlashVibeApplication/Display/AgentMonitorDisplayProjection.swift",
    "Sources/SlashVibeApplication/Display/DisplayCoordinator.swift",
    "Sources/SlashVibeApplication/Display/ScreenSettingsCoordinator.swift",
    "Sources/SlashVibeApplication/FirmwareUpdate/ScreenFirmwareUpdateCoordinator.swift",
    "Sources/SlashVibeApplication/Onboarding/DeviceTutorialCoordinator.swift",
    "Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift",
    "Sources/SlashVibeDeviceBridge/ScreenFirmwareUpdateOTACommand.swift",
    "Sources/SlashVibeDeviceBridge/ScreenFirmwareUpdateOTAControlWire.swift",
    "Sources/SlashVibeDeviceClient/DeviceRuntimeIPC/DeviceRuntimeIPCClient.swift",
    "Sources/SlashVibeDeviceClient/DeviceRuntimeIPC/DeviceRuntimeIPCConnection.swift",
    "Sources/SlashVibeDeviceClient/FirmwareUpdate/ScreenFirmwareMaintenanceTransfer.swift",
    "Sources/SlashVibeDeviceProtocols/USBHDLC/USBSnapshotTransaction.swift",
    "Sources/SlashVibeDeviceRuntimeCore/FirmwareUpdate/ScreenFirmwareUpdateControlServer.swift",
    "Sources/SlashVibeDeviceRuntimeCore/DeviceRuntimeIPC/DeviceRuntimeIPCServer.swift",
    "Sources/SlashVibeDeviceRuntimeCore/Transport/CDCTransport.swift",
    "Sources/SlashVibeDeviceRuntimeCore/Transport/CDCConnection.swift",
    "Sources/SlashVibeInfrastructure/AgentMonitoring/Hooks/HookInstaller.swift",
    "Sources/SlashVibeInfrastructure/AgentMonitoring/IPC/CodexIPCReplyClient.swift",
    "Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/Claude/ClaudeObservationAdapter.swift",
    "Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/OpenCode/OpenCodeObservationAdapter.swift",
    "Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Claude/ClaudeTranscriptIngress.swift",
    "Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Codex/CodexRolloutParser.swift",
    "Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginLinkServer.swift",
    "Sources/SlashVibeInfrastructure/WindowSwitch/SystemWindowSwitcher.swift",
    "Sources/SlashVibeInfrastructure/Voice/FocusedTextTranscriptPublisher.swift",
})


def effective_lines(text: str) -> tuple[int, int]:
    """Return (effective, total) lines: non-blank, outside comments."""
    total = 0
    effective = 0
    block_depth = 0
    for raw in text.splitlines():
        total += 1
        s = raw.strip()
        if block_depth > 0:
            while True:
                close = s.find("*/")
                open_ = s.find("/*")
                if close != -1 and (open_ == -1 or close < open_):
                    block_depth -= 1
                    s = s[close + 2:]
                    continue
                if open_ != -1:
                    block_depth += 1
                    s = s[open_ + 2:]
                    continue
                break
            if s.strip():
                effective += 1
            continue
        if not s:
            continue
        if s.startswith("//"):
            continue
        if "/*" in s:
            s, opened = strip_inline_block_open(s, block_depth)
            block_depth = opened
            if s.strip():
                effective += 1
            continue
        effective += 1
    return effective, total


def strip_inline_block_open(s: str, depth: int) -> tuple[str, int]:
    """Consume `/*`/`*/` pairs from a line, tracking depth across the line."""
    while True:
        open_ = s.find("/*")
        close = s.find("*/")
        if open_ != -1 and (close == -1 or open_ < close):
            depth += 1
            s = s[open_ + 2:]
            continue
        if depth > 0 and close != -1:
            depth -= 1
            s = s[close + 2:]
            continue
        break
    return s, depth


def header_marker_reason(lines: list[str]) -> str | None:
    """Return the marker's reason, or None when no marker is present."""
    for raw in lines[:MARKER_HEADER_LINES]:
        m = MARKER.match(raw.strip())
        if m:
            return m.group(1).strip()
    return None


def scan() -> int:
    scanned = 0
    marker_exempt: list[tuple[str, int]] = []
    legacy_hit: list[str] = []
    violations: list[tuple[str, int, int]] = []
    marker_without_reason: list[str] = []

    for path in sorted(SCAN_DIR.rglob("*.swift")):
        rel = str(path.relative_to(ROOT))
        if any(path.is_relative_to(d) for d in EXEMPT_DIRS):
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        eff, total = effective_lines(text)
        scanned += 1
        if eff <= LIMIT:
            continue
        reason = header_marker_reason(text.splitlines())
        if reason is not None and not reason:
            marker_without_reason.append(rel)
            continue
        if reason is not None:
            marker_exempt.append((rel, eff))
            continue
        if rel in LEGACY_INVENTORY:
            legacy_hit.append(rel)
            continue
        violations.append((rel, eff, total))

    for rel in sorted(marker_without_reason):
        print(f"error: {rel}: file-length-exempt marker is missing a reason", file=sys.stderr)
    for rel, eff in sorted(marker_exempt):
        print(f"exempt(marker): {rel} ({eff} lines)")
    for rel in sorted(legacy_hit):
        print(f"exempt(legacy): {rel}")
    if violations:
        print(
            f"file length: {len(violations)} files exceed {LIMIT} effective lines"
            " (non-blank, non-comment; same counting as ZCode max-lines):",
            file=sys.stderr,
        )
        for rel, eff, total in violations:
            print(f"  {eff} effective / {total} total lines  {rel}", file=sys.stderr)
        print(
            "Pick one of two ways to handle it: split the module (multiple primary types / mixed concerns / MARK sections that share no"
            " private state → there is a natural seam); or, after confirming it is a single highly cohesive type and that splitting would widen the concurrency/lifecycle"
            " boundary, add `// file-length-exempt: <cohesion reason>` to the file header."
            " For files that predate the rule see LEGACY_INVENTORY in this script (it may only shrink; new over-limit files must not be added).",
            file=sys.stderr,
        )
        return 1
    if marker_without_reason:
        return 1
    print(
        f"file length check: OK ({scanned} files, "
        f"{len(marker_exempt)} marker-exempt, {len(legacy_hit)} legacy)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(scan())

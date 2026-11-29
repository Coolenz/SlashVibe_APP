#!/usr/bin/env python3
"""Hardcoded copy check: UI text must come from the copy tables (L10n / NextCopy / CreatorCopy ...), not be written directly in views.

Scans string literals in UI calls under `Sources/SlashVibeApp`: `Text("…")`, `Button("…")`, `Label("…")`,
`Toggle("…")`, `Menu("…")`, `TextField("…")`, `.help("…")`, `.accessibilityLabel("…")`,
`title: "…"`, `label: "…"`, `message: "…"`, `placeholder: "…"`.
After stripping `\\(…)` interpolation, anything that still contains Chinese characters or two or more consecutive Latin letters counts as hardcoded copy.

Exceptions:
- `ALLOWED_LITERALS`: untranslated proper nouns such as product names, brand words, and protocol names.
- `EXEMPT_PATHS`: diagnostic screens that appear only in developer mode or DEBUG builds and are not user-facing.
- Comment `// l10n-exempt: <reason>` (on the same line or the line above): individual literals that must be hardcoded (the reason is required).
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "Sources" / "SlashVibeApp"

ALLOWED_LITERALS = {
    "SlashVibe", "S", "ashVibe", "Codex", "Claude", "Claude Code", "Claude Desktop", "Codex.app", "Grok Bot",
    "iTerm", "Terminal", "Ghostty", "Warp", "WezTerm", "Visual Studio Code", "Cursor", "VS Code",
    # "\u7b80\u4f53\u4e2d\u6587" is "Simplified Chinese" written in Chinese.
    "English", "\u7b80\u4f53\u4e2d\u6587", "Google", "Pro", "Lite", "Free", "API", "OK", "KEY1", "KEY2", "KEY3", "KEY4",
    "Discord", "OpenAI ·", "Anthropic ·", "Command + V",
}

# Diagnostic and engineering screens that appear only under DEBUG or developer mode; user-facing pages must not go in here.
EXEMPT_PATHS = [
    "Features/Diagnostics/",
    "Features/Settings/Device/",
    "Features/Debug/",
    "Overlays/Debug/",
    "Features/Preview/",
    "DesignSystem/Previews/",
    # Sample content in the onboarding pages that simulates third-party App (Gmail, Slack) screens.
    "Features/Onboarding/OnboardingScenarioPreview.swift",
    # Protocol identifiers of the hardware bridge, not UI text.
    "HardwareBridge/",
]

CALL = re.compile(
    r'(?:\b(?:Text|Button|Label|Toggle|Menu|TextField|SecureField)\(\s*'
    r'|\.(?:help|accessibilityLabel|accessibilityHint|navigationTitle)\(\s*'
    r'|\b(?:title|label|message|placeholder|subtitle|caption):\s*)'
    r'"((?:[^"\\]|\\.)*)"'
)
VISIBLE = re.compile(r"[\u4e00-\u9fff]|[A-Za-z]{2,}")  # a CJK ideograph, or two or more Latin letters


def strip_interpolations(literal: str) -> str:
    """Strip `\\(…)` interpolation (parentheses may nest to any depth)."""
    out, i = [], 0
    while i < len(literal):
        if literal.startswith("\\(", i):
            depth, i = 1, i + 2
            while i < len(literal) and depth:
                depth += {"(": 1, ")": -1}.get(literal[i], 0)
                i += 1
        else:
            out.append(literal[i])
            i += 1
    return "".join(out)


def is_exempt(rel: str) -> bool:
    return any(rel.startswith(prefix) for prefix in EXEMPT_PATHS)


def main() -> int:
    hits: list[str] = []
    for path in sorted(SOURCES.rglob("*.swift")):
        rel = path.relative_to(SOURCES).as_posix()
        if is_exempt(rel) or rel.startswith("Localization/"):
            continue
        in_debug = 0
        previous = ""
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            stripped = line.strip()
            exempt_above = previous.startswith("// l10n-exempt:")
            previous = stripped
            if stripped.startswith("#if DEBUG"):
                in_debug += 1
            elif stripped.startswith("#endif") and in_debug:
                in_debug -= 1
            if in_debug or exempt_above or stripped.startswith("//") or "l10n-exempt:" in line:
                continue
            code = line.split("//", 1)[0] if '"' not in line.split("//", 1)[-1] else line
            for match in CALL.finditer(code):
                literal = match.group(1)
                visible = strip_interpolations(literal).strip()
                if not visible or visible in ALLOWED_LITERALS or not VISIBLE.search(visible):
                    continue
                hits.append(f"{rel}:{number}: \"{literal}\"")
    if hits:
        print(f"hard-coded strings: {len(hits)} UI literal(s) outside the string tables:")
        print("\n".join(hits))
        return 1
    print("hard-coded strings check: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())

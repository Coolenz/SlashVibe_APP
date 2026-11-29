#!/usr/bin/env python3
"""Localization key coverage guard.

Validates every String Catalog (.xcstrings) against the Swift sources that
reference it, in both directions, with per-table attribution:

  forward  — every key literal passed to a localization call must exist in the
             table that call routes to (from the call's `table:` label or the
             UserFacingMessage bridge → "Voice").
  reverse  — every catalog key must be referenced in its own table, either by a
             literal or by a resolvable interpolated key; otherwise it is stale
             and must be deleted from the catalog (or explicitly allowlisted).

Also enforces non-empty en values and format-placeholder consistency across
languages. Exit code 1 on any error; warnings do not fail the run.
"""

from __future__ import annotations

import json
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
CATALOG_DIR = ROOT / "Sources/SlashVibeApp/Resources/Localization"
SCAN_DIRS = [ROOT / "Sources", ROOT / "Tests"]

SOURCE_LANGUAGE = "en"
BRIDGE_TABLE = "Voice"  # L10n.resolve routes UserFacingMessage keys here
# Catalog keys that are intentionally not referenced by any literal yet.
ALLOWED_STALE_KEYS: set[str] = set()

# L10n.xxx(key, ...) helpers -> catalog table.
L10N_TABLES = {
    "L10n.string": None,  # table always comes from the call's label
    "L10n.resolve": "SKIP",  # takes a UserFacingMessage, not a key
}

CALL_START = re.compile(
    r"(?:"
    r"\bL10n\.[A-Za-z_][A-Za-z0-9_]*\("          # L10n.string(
    r"|\bString\(localized"                     # String(localized: (paren is part of the match)
    r"|\.key\("
    r"|(?<![A-Za-z0-9_])(?:UserFacingMessage|userMessage)\(\s*key:\s*\""
    r")"
)
DOTTED_KEY = re.compile(r"[a-z][A-Za-z0-9]*(?:\.[A-Za-z0-9_]+)+$")
SINGLE_KEY = re.compile(r"[a-z][A-Za-z0-9]+$")
TABLE_LABEL = re.compile(r'\btable:\s*"([A-Za-z0-9_.]+)"')
PLACEHOLDER = re.compile(r"%(?:(\d+)\$)?[0-9.]*[@a-zA-Z]")


def load_catalogs():
    tables = {}
    for path in sorted(CATALOG_DIR.glob("*.xcstrings")):
        name = path.stem
        data = json.loads(path.read_text(encoding="utf-8"))
        entries = {}
        for key, value in data.get("strings", {}).items():
            langs = {}
            for lang, loc in value.get("localizations", {}).items():
                # Plural variants are validated for placeholders in the other form (all forms share the same parameter set).
                plural = loc.get("variations", {}).get("plural", {})
                unit = plural.get("other", loc).get("stringUnit", {})
                langs[lang] = unit.get("value", "")
            entries[key] = langs
        tables[name] = {
            "path": path,
            "source_language": data.get("sourceLanguage", "en"),
            "keys": entries,
        }
    return tables


def iter_swift_files():
    for base in SCAN_DIRS:
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.swift")):
            yield path


def scan_string_literal(source: str, index: int) -> tuple[str | None, int]:
    if index >= len(source) or source[index] != '"':
        return None, index
    match = re.match(r'"([^"\\]|\\.)*"', source[index:])
    if match is None:
        return None, index
    return match.group(0)[1:-1], index + match.end()


def first_string_argument(source: str, start: int) -> tuple[str | None, int, int]:
    """Scan the whole call for its first string literal and the call's end.

    Returns (literal, literal_end, call_end). The literal is the first string
    that appears before any string belonging to later arguments; the scan runs
    to the matching `)` so `table:` labels after the first comma are covered.
    """
    depth = 0
    index = start
    length = len(source)
    literal: str | None = None
    literal_end = start
    while index < length:
        char = source[index]
        if char == "/" and source[index + 1 : index + 2] == "/":
            newline = source.find("\n", index)
            if newline < 0:
                break
            index = newline + 1
            continue
        if char == '"':
            match = re.match(r'"([^"\\]|\\.)*"', source[index:])
            if match is None:
                return literal, literal_end, index
            if literal is None:
                literal = match.group(0)[1:-1]
                literal_end = index + match.end()
            index += match.end()
            continue
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth <= 0:
                return literal, literal_end, index
        index += 1
    return literal, literal_end, length


def table_label_in_call(source: str, start: int, end: int) -> str | None:
    match = TABLE_LABEL.search(source[start:end])
    return match.group(1) if match else None


def resolve_helper_table(name: str) -> str | None:
    if name in {"key", ".key"}:
        return BRIDGE_TABLE
    if name.startswith("L10n."):
        return L10N_TABLES.get(name)
    return None


def extract_references(path: Path):
    """Yield (literal, table_hint, location) for localization call sites."""
    try:
        source = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        return
    line_starts = [0]
    for line in source.splitlines(keepends=True):
        line_starts.append(line_starts[-1] + len(line))

    def line_of(offset: int) -> int:
        low, high = 0, len(line_starts) - 1
        while low < high:
            mid = (low + high + 1) // 2
            if line_starts[mid] <= offset:
                low = mid
            else:
                high = mid - 1
        return low + 1

    rel = path.relative_to(ROOT)
    for match in CALL_START.finditer(source):
        token = match.group(0)
        location = f"{rel}:{line_of(match.start())}"
        if token.endswith('"'):
            # Label form (userMessage(key: "...")); bridge-routed.
            literal, _ = scan_string_literal(source, match.end() - 1)
            if literal is None:
                continue
            table = BRIDGE_TABLE
        else:
            open_paren = source.find("(", match.end() - 1)
            if open_paren < 0:
                continue
            literal, literal_end, call_end = first_string_argument(source, open_paren + 1)
            if literal is None:
                continue
            helper = re.search(r"([A-Za-z0-9_.]+)\($", token)
            if helper and L10N_TABLES.get(helper.group(1)) == "SKIP":
                continue
            table = None
            if helper:
                table = resolve_helper_table(helper.group(1))
            if table is None:
                table = table_label_in_call(source, open_paren + 1, call_end)
        if table == "SKIP":
            continue
        if not (DOTTED_KEY.fullmatch(literal) or SINGLE_KEY.fullmatch(literal)):
            continue
        if literal in {"false", "true"}:
            continue
        yield literal, table, location


def resolve_interpolation(pattern: str, all_keys: set[str]) -> set[str]:
    """Match `"prefix.\\(x).suffix"` fragments against real catalog keys."""
    parts = re.split(r"\\\([^)]*\)", pattern)
    regex = "^" + "[^.\"]+".join(re.escape(part) for part in parts) + "$"
    try:
        compiled = re.compile(regex)
    except re.error:
        return set()
    return {key for key in all_keys if compiled.match(key)}


def scan_references():
    referenced = defaultdict(lambda: defaultdict(set))  # table -> key -> set of file:line
    floating = defaultdict(set)  # key -> locations (no table attribution)
    interpolated = defaultdict(set)  # pattern -> locations
    for path in iter_swift_files():
        for literal, table, location in extract_references(path):
            if "\\(" in literal:
                normalized = re.sub(r"\([^)]*\)", "\\(...)", literal)
                interpolated[normalized].add(location)
                continue
            if table is None:
                floating[literal].add(location)
            else:
                referenced[table][literal].add(location)
    return referenced, floating, interpolated


def placeholders(value: str) -> list[str]:
    value = value.replace("%%", "")
    found = []
    for match in PLACEHOLDER.finditer(value):
        positional = match.group(1)
        token = match.group(0)
        found.append(f"{positional}${token[len(positional) + 1:]}" if positional else token)
    return sorted(found)


def main() -> int:
    tables = load_catalogs()
    if not tables:
        print("error: no .xcstrings catalogs found")
        return 1

    all_keys = set()
    for table in tables.values():
        all_keys.update(table["keys"])

    referenced, floating, interpolated = scan_references()
    errors = []
    warnings = []

    # Forward: attributed literals must exist in their own table; floating
    # literals (table unknown) must exist somewhere.
    for table_name, keys in sorted(referenced.items()):
        for key, locations in sorted(keys.items()):
            if key not in tables.get(table_name, {}).get("keys", {}):
                for location in sorted(locations):
                    errors.append(f"missing key {key!r} (table {table_name}) at {location}")
    for key, locations in sorted(floating.items()):
        if key not in all_keys:
            for location in sorted(locations):
                errors.append(f"missing key {key!r} at {location}")

    # Interpolated fragments must resolve to at least one real key.
    for pattern, locations in sorted(interpolated.items()):
        if not resolve_interpolation(pattern, all_keys):
            for location in sorted(locations):
                errors.append(f"interpolated key {pattern!r} matches no catalog key at {location}")

    # Reverse: every key must be referenced in its own table.
    for name, table in sorted(tables.items()):
        used = referenced.get(name, {})
        for key in sorted(table["keys"]):
            if key in used or key in floating or key in ALLOWED_STALE_KEYS:
                continue
            errors.append(f"stale key {key!r} in {name}")

    # Per-key value checks.
    for name, table in sorted(tables.items()):
        if table["source_language"] != SOURCE_LANGUAGE:
            warnings.append(f"{name}: sourceLanguage={table['source_language']!r} (expected {SOURCE_LANGUAGE!r})")
        for key, langs in sorted(table["keys"].items()):
            en_value = langs.get(SOURCE_LANGUAGE, "")
            if not en_value.strip():
                errors.append(f"{name}: missing {SOURCE_LANGUAGE} value for {key!r}")
            expected = placeholders(en_value)
            for lang, value in sorted(langs.items()):
                if lang == SOURCE_LANGUAGE:
                    continue
                if not value.strip():
                    warnings.append(f"{name}: {key!r} has no {lang} translation")
                elif placeholders(value) != expected:
                    errors.append(
                        f"{name}: {key!r} placeholder mismatch {lang}={placeholders(value)} vs en={expected}"
                    )

    used_total = sum(len(keys) for keys in referenced.values())
    print(f"localization: {len(tables)} tables, {len(all_keys)} keys, {used_total} referenced, "
          f"{len(floating)} floating literals, {len(interpolated)} interpolation patterns")
    for warning in warnings:
        print(f"warn: {warning}")
    for error in errors:
        print(f"error: {error}")
    print(f"localization check: {'FAILED' if errors else 'OK'} "
          f"({len(errors)} errors, {len(warnings)} warnings)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

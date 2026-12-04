#!/usr/bin/env python3
"""Documentation rules guard (docs/governance.md).

Checks every Markdown file under docs/ against docs/governance.md: the length
budget of its kind, the skeleton headings of its kind, a flat structure, and
internal links and wikilinks that resolve (file and anchor). The kind follows
the path; the front matter may only declare `kind: reference` — there is no
status, presence means adopted. A budget counts non-blank lines outside the
front matter and code blocks.

Run with --report to print the findings without failing.
"""

from __future__ import annotations

import re
import sys
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
DOCS = ROOT / "docs"

# kind -> budget in counted lines; a kind missing here has no budget. The kind
# follows the path (docs/governance.md "Kinds of document"); `kind: reference`
# in the front matter overrides it.
BUDGET = {"index": 100, "overview": 120, "explanation": 180, "adr": 100, "pitfall": 80}
# kind -> one group of accepted headings per required section, lowercase; the order must hold.
SKELETON = {
    "adr": [["context"], ["decision"], ["consequences"]],
    "pitfall": [
        ["symptom", "症状"],
        ["root cause", "根因"],
        ["clues", "判断线索"],
        ["rules", "规避规则"],
    ],
    "overview": [["responsibilities"], ["core contract"]],
}
READING_ORDER = re.compile(r"reading (order|path)|阅读顺序", re.IGNORECASE)
FLAT_LINES, FLAT_SECTIONS = 120, 6
# The kinds that carry rules: the four folder kinds plus the three shapes a document
# under architecture/ or modules/ takes. governance has no budget and no skeleton.
KINDS = {"index", "adr", "pitfall", "overview", "explanation", "reference"}

FRONT_KEY = re.compile(r"^([A-Za-z_][\w-]*):\s*(.*)$")
FRONT_ITEM = re.compile(r"^\s+-\s+")
FENCE = re.compile(r"^\s*(```|~~~)")
HEADING = re.compile(r"^(#{1,6})\s+(.+?)\s*#*\s*$")
LINK = re.compile(r"\]\(([^)\s]+)\)")
WIKILINK = re.compile(r"\[\[([^\]]+)\]\]")
EXTERNAL = ("http://", "https://", "mailto:")


def split_front_matter(text: str):
    """Return (meta, body, first_body_line). meta is None without a front matter; list values become lists."""
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return None, text, 1
    meta: dict = {}
    index = 1
    while index < len(lines) and lines[index].strip() != "---":
        match = FRONT_KEY.match(lines[index])
        if match:
            key, value = match.group(1), match.group(2).strip()
            if value:
                meta[key] = value
            else:
                items = []
                index += 1
                while index < len(lines) and FRONT_ITEM.match(lines[index]):
                    items.append(FRONT_ITEM.sub("", lines[index]).strip())
                    index += 1
                meta[key] = items
                continue
        index += 1
    return meta, "\n".join(lines[index + 1 :]), index + 2


def scan_body(body: str, first_line: int):
    """Return (counted_lines, headings): headings are (line, level, text); code blocks are skipped."""
    counted = 0
    headings = []
    in_code = False
    for offset, line in enumerate(body.split("\n")):
        if FENCE.match(line):
            in_code = not in_code
            continue
        if in_code:
            continue
        if line.strip():
            counted += 1
        match = HEADING.match(line)
        if match:
            headings.append((first_line + offset, len(match.group(1)), match.group(2)))
    return counted, headings


def kind_of(path: Path, meta: dict) -> str | None:
    if meta.get("kind") == "reference":
        return "reference"
    if path.name == "README.md":
        return "index"
    if path == DOCS / "governance.md":
        return "governance"
    if path.parent.name == "adr":
        return "adr"
    if path.parent.name == "pitfalls":
        return "pitfall"
    return "overview" if path.name == "overview.md" else "explanation"


def slug(text: str) -> str:
    """GitHub-style heading anchor: lowercase, punctuation dropped, each space one hyphen."""
    text = re.sub(r"[`*_]", "", text.strip().lower())
    return re.sub(r"[^\w\- ]", "", text).replace(" ", "-")


def section_name(text: str) -> str:
    """Heading text minus a trailing parenthesized qualifier, lowercase: 根因（macOS 26 实测） → 根因."""
    text = re.sub(r"\s*[（(][^（）()]*[)）]\s*$", "", text.strip())
    return text.lower()


class Headings:
    """Heading texts per document, read once."""

    def __init__(self):
        self.cache: dict[Path, list[str]] = {}

    def of(self, path: Path) -> list[str]:
        if path not in self.cache:
            try:
                _, body, first = split_front_matter(path.read_text(encoding="utf-8", errors="replace"))
                self.cache[path] = [text for _, _, text in scan_body(body, first)[1]]
            except OSError:
                self.cache[path] = []
        return self.cache[path]


def has_anchor(path: Path, anchor: str, headings: Headings, verbatim: bool) -> bool:
    if not anchor or not path.name.endswith(".md"):
        return True
    anchor = urllib.parse.unquote(anchor)
    texts = headings.of(path)
    if verbatim:
        return anchor.lower() in {text.strip().lower() for text in texts}
    return slug(anchor) in {slug(text) for text in texts}


def resolve_wikilink(source: Path, target: str):
    """Return (path, anchor) for an Obsidian wikilink; the path is None when it does not resolve."""
    name, _, anchor = target.strip().partition("#")
    name = name.strip()
    if not name:
        return source, anchor
    for candidate in (DOCS / f"{name}.md", DOCS / name):
        if candidate.is_file():
            return candidate, anchor
    matches = [p for p in DOCS.rglob(f"{Path(name).name}.md")]
    return (matches[0] if len(matches) == 1 else None), anchor


def main(argv: list[str]) -> int:
    report_only = "--report" in argv
    unknown = [a for a in argv if a not in {"--report"}]
    if unknown:
        print(f"unknown argument: {unknown[0]}", file=sys.stderr)
        return 2

    headings = Headings()
    findings: list[tuple[str, int, str, str]] = []
    files = sorted(DOCS.rglob("*.md"))

    def add(path: Path, line: int, category: str, message: str):
        findings.append((str(path.relative_to(ROOT)), line, category, message))

    for path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        meta, body, first = split_front_matter(text)
        if meta is None:
            meta = {}
        elif meta.get("kind") not in (None, "reference"):
            add(path, 1, "front matter", f"unknown kind {meta['kind']!r}")

        counted, titles = scan_body(body, first)
        kind = kind_of(path, meta)
        if kind in KINDS:
            budget = BUDGET.get(kind)
            if budget is not None and counted > budget:
                add(path, 1, "budget", f"{kind}: {counted} lines, budget {budget}")
            levels = [(line, section_name(text)) for line, level, text in titles if level == 2]
            cursor = 0
            for group in SKELETON.get(kind, []):
                found = next(
                    (i for i in range(cursor, len(levels)) if levels[i][1] in group), None
                )
                if found is None:
                    add(path, 1, "skeleton", f"{kind}: section {group[0]!r} missing or out of order")
                else:
                    cursor = found + 1
            if kind == "index" and not any(
                level == 2 and READING_ORDER.search(text) for _, level, text in titles
            ):
                add(path, 1, "skeleton", "index: no reading-order section")
            sections = sum(1 for _, level, _ in titles if level == 2)
            subsections = sum(1 for _, level, _ in titles if level >= 3)
            if kind in {"overview", "explanation"} and counted > FLAT_LINES and sections >= FLAT_SECTIONS and subsections == 0:
                add(path, 1, "flat", f"{counted} lines, {sections} sections, no subsections")

        in_code = False
        for offset, line in enumerate(body.split("\n")):
            if FENCE.match(line):
                in_code = not in_code
                continue
            if in_code:
                continue
            line_number = first + offset
            for match in LINK.finditer(line):
                target = match.group(1).strip("<>")
                if target.startswith(EXTERNAL):
                    continue
                name, _, anchor = target.partition("#")
                dest = (path.parent / urllib.parse.unquote(name)).resolve() if name else path
                if name and not dest.exists():
                    add(path, line_number, "link", f"not found: {target}")
                elif not has_anchor(dest, anchor, headings, verbatim=False):
                    add(path, line_number, "link", f"no such heading: {target}")
            for match in WIKILINK.finditer(line):
                target = match.group(1).split("|")[0]
                dest, anchor = resolve_wikilink(path, target)
                if dest is None:
                    add(path, line_number, "link", f"not found: [[{target}]]")
                elif not anchor.startswith("^") and not has_anchor(
                    dest, anchor, headings, verbatim=True
                ):
                    add(path, line_number, "link", f"no such heading: [[{target}]]")

    for rel, line, _, message in sorted(findings):
        print(f"{rel}:{line}: {message}")
    by_category: dict[str, int] = {}
    for _, _, category, _ in findings:
        by_category[category] = by_category.get(category, 0) + 1
    summary = "  ".join(f"{category} {by_category[category]}" for category in sorted(by_category))
    flagged = len({rel for rel, _, _, _ in findings})
    print(f"documentation check: {len(findings)} findings in {flagged} of {len(files)} documents"
          + (f"\n  {summary}" if summary else ""))

    if findings and not report_only:
        print("documentation rules: docs/governance.md", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""Loader for declarative JSON E2E scenario cases."""

from __future__ import annotations

import dataclasses
import json
import pathlib
from typing import Any

from harness.mock_llm import Turn, load_turns


@dataclasses.dataclass(frozen=True)
class SessionSpec:
    """One agent session launched inside a scenario."""

    name: str
    prompt: str
    turns: tuple[Turn, ...]
    permission_mode: str | None = None    # the agent CLI's own permission mode; None leaves its default


@dataclasses.dataclass(frozen=True)
class ScenarioCase:
    id: str
    harness: str
    summary: str
    sessions: tuple[SessionSpec, ...]
    steps: tuple[dict[str, Any], ...]
    source: pathlib.Path


def _load_sessions(data: dict[str, Any]) -> tuple[SessionSpec, ...]:
    """`sessions` lists several; without it the scenario's own `prompt` and `turns` are one session, named `main`."""
    if "sessions" in data:
        items, default_name = data["sessions"], "session"
    else:
        items, default_name = [data], "main"
    return tuple(
        SessionSpec(
            name=str(item.get("name") or default_name or f"session-{index + 1}"),
            prompt=str(item["prompt"]),
            turns=load_turns(item["turns"]),
            permission_mode=str(item["permission_mode"]) if item.get("permission_mode") else None,
        )
        for index, item in enumerate(items)
    )


def load_scenario(path: pathlib.Path) -> ScenarioCase:
    data = json.loads(path.read_text(encoding="utf-8"))
    return ScenarioCase(
        id=str(data["id"]),
        harness=str(data["harness"]),
        summary=str(data["summary"]),
        sessions=_load_sessions(data),
        steps=tuple(dict(step) for step in data["steps"]),
        source=path,
    )


def load_scenarios_by_harness(root: pathlib.Path) -> dict[str, list[ScenarioCase]]:
    grouped: dict[str, list[ScenarioCase]] = {}
    for path in sorted(root.rglob("*.json")):
        case = load_scenario(path)
        grouped.setdefault(case.harness, []).append(case)
    return grouped

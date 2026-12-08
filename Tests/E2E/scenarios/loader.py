"""Loader for declarative JSON E2E scenario cases."""

from __future__ import annotations

import dataclasses
import json
import pathlib

from harness.mock_llm import Turn, load_turns


@dataclasses.dataclass(frozen=True)
class ScenarioExpect:
    tool_result_contains: str
    transcript_contains: str


@dataclasses.dataclass(frozen=True)
class ScenarioCase:
    id: str
    harness: str
    summary: str
    prompt: str
    turns: tuple[Turn, ...]
    device_keys: tuple[str, ...]
    expect: ScenarioExpect
    source: pathlib.Path


def load_scenario(path: pathlib.Path) -> ScenarioCase:
    data = json.loads(path.read_text(encoding="utf-8"))
    expect_raw = data["expect"]
    return ScenarioCase(
        id=str(data["id"]),
        harness=str(data["harness"]),
        summary=str(data["summary"]),
        prompt=str(data["prompt"]),
        turns=load_turns(data["turns"]),
        device_keys=tuple(str(key) for key in data["device_keys"]),
        expect=ScenarioExpect(
            tool_result_contains=str(expect_raw["tool_result_contains"]),
            transcript_contains=str(expect_raw["transcript_contains"]),
        ),
        source=path,
    )


def load_scenarios_by_harness(root: pathlib.Path) -> dict[str, list[ScenarioCase]]:
    grouped: dict[str, list[ScenarioCase]] = {}
    for path in sorted(root.rglob("*.json")):
        case = load_scenario(path)
        grouped.setdefault(case.harness, []).append(case)
    return grouped

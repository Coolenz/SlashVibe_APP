"""Shared primitives for scripted mock LLM servers."""

from __future__ import annotations

import dataclasses
from typing import Any, Sequence, Union


@dataclasses.dataclass(frozen=True)
class ToolCall:
    """One model turn that invokes a tool using the agent's real tool name and JSON input."""

    name: str
    input: dict[str, Any]
    id: str = "toolu_e2e_1"


@dataclasses.dataclass(frozen=True)
class TextReply:
    """One model turn that replies with plain text and ends the turn."""

    text: str


Turn = Union[ToolCall, TextReply]


def load_turns(raw_turns: Sequence[dict[str, Any]]) -> tuple[Turn, ...]:
    """Parse JSON turn objects into typed `ToolCall` / `TextReply` instances."""
    parsed: list[Turn] = []
    for index, item in enumerate(raw_turns):
        kind = item.get("type")
        if kind == "tool_call":
            parsed.append(ToolCall(
                name=str(item["name"]),
                input=dict(item.get("input") or {}),
                id=str(item.get("id") or f"toolu_e2e_{index + 1}"),
            ))
        elif kind == "text":
            parsed.append(TextReply(text=str(item["text"])))
        else:
            raise ValueError(f"unsupported turn type at index {index}: {kind!r}")
    return tuple(parsed)

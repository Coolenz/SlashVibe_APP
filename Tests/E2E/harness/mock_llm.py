"""Shared primitives for scripted mock LLM servers: what a scenario's turns are and how they are served."""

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


class TurnScript:
    """The turns of one scenario, served in request order; the last one again once the script is used up.

    The request's tool list is not consulted for what to serve: an agent may hold tools back from it (the claude CLI
    defers some behind a search tool) and still run the call. A tool missing from the list is a remark for a failing
    run, never a skipped turn. A protocol mock calls `next_turn` under its own lock.
    """

    def __init__(self, turns: Sequence[Turn]) -> None:
        if not turns:
            raise ValueError("a scenario needs at least one turn")
        self.turns = tuple(turns)
        self.notes: list[str] = []                  # what a failing run should know, once per distinct remark
        self._cursor = 0

    def next_turn(self, offered_tools: Sequence[str]) -> Turn:
        index = min(self._cursor, len(self.turns) - 1)
        turn = self.turns[index]
        if isinstance(turn, ToolCall) and turn.name not in offered_tools:
            self.note(f"turn {index + 1} calls tool {turn.name!r}, which is not in the request's tool list "
                      f"(listed: {', '.join(sorted(offered_tools))})")
        self._cursor += 1
        return turn

    def note(self, remark: str) -> None:
        """Remember what was seen, once however often it repeats."""
        if not self.notes or self.notes[-1] != remark:
            self.notes.append(remark)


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

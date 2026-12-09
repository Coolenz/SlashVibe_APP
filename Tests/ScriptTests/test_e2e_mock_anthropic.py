import json
import pathlib
import sys
import unittest
import urllib.request

E2E = pathlib.Path(__file__).resolve().parents[1] / "E2E"
sys.path.insert(0, str(E2E))
from harness.mock_anthropic import MockAnthropic  # noqa: E402
from harness.mock_llm import TextReply, ToolCall  # noqa: E402
sys.path.pop(0)

PROMPT = "Plan a two-step rollout, then present the plan for approval."


def side_request() -> dict:
    """What the claude CLI sends to name a session: the prompt quoted inside its own instruction, and no tools."""
    return {"model": "mock-model", "system": "You are naming a coding session", "tools": [],
            "messages": [{"role": "user", "content": [
                {"type": "text", "text": f"<session> {PROMPT} </session> Write the title in its language."}]}]}


def conversation_request() -> dict:
    """The first turn of the conversation the scenario scripts."""
    return {"model": "mock-model", "tools": [{"name": "ExitPlanMode"}],
            "messages": [{"role": "user", "content": [
                {"type": "text", "text": "<system-reminder>Attribution</system-reminder>"},
                {"type": "text", "text": PROMPT}]}]}


class MockAnthropicTest(unittest.TestCase):
    # A scenario scripts one conversation. A side request of the agent's arrives before its first turn and would take
    # the first turn for itself, and the scenario's tool call would never reach the agent.

    def test_a_side_request_is_answered_without_taking_a_turn(self):
        turns = [ToolCall(name="ExitPlanMode", input={}), TextReply(text="done")]
        mock = MockAnthropic(turns=turns, prompt=PROMPT).start()
        try:
            self.assertNotIn("ExitPlanMode", self.answer(mock, side_request()))
            self.assertIn("ExitPlanMode", self.answer(mock, conversation_request()))
        finally:
            mock.stop()

    def answer(self, mock: MockAnthropic, body: dict) -> str:
        request = urllib.request.Request(
            mock.base_url + "/v1/messages", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(request, timeout=10) as response:
            return response.read().decode()


if __name__ == "__main__":
    unittest.main()

import pathlib
import sys
import unittest

E2E = pathlib.Path(__file__).resolve().parents[1] / "E2E"
sys.path.insert(0, str(E2E))
from harness.mock_llm import TextReply, ToolCall, TurnScript  # noqa: E402
sys.path.pop(0)


class TurnScriptTest(unittest.TestCase):
    # A scenario reads as a sequence of turns: a turn the mock leaves out moves every later turn up, and the agent
    # then waits at a step for something the scenario never sent.

    def test_the_turns_come_in_request_order_and_the_last_one_repeats(self):
        ask, done = ToolCall(name="AskUserQuestion", input={"questions": []}), TextReply(text="done")
        script = TurnScript([ask, done])
        served = [script.next_turn(["AskUserQuestion"]) for _ in range(4)]
        self.assertEqual([ask, done, done, done], served)
        self.assertEqual([], script.notes)

    def test_a_tool_left_out_of_the_request_list_is_still_served_and_noted_once(self):
        # The claude CLI keeps some tools out of the request's list and runs them all the same.
        exit_plan, done = ToolCall(name="ExitPlanMode", input={}), TextReply(text="done")
        script = TurnScript([exit_plan, done])
        served = [script.next_turn(["Read", "ToolSearch"]) for _ in range(3)]
        self.assertEqual([exit_plan, done, done], served)
        self.assertEqual(1, len(script.notes))
        self.assertIn("'ExitPlanMode'", script.notes[0])


if __name__ == "__main__":
    unittest.main()

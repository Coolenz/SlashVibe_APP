# A conflict resolved by taking one side's file drops the other side's lines

## Symptom

- A branch is rebased onto a `main` that restructured the same files. The pre-checks, every suite and every scenario pass, and the end-to-end run fails at its first key press: `FAIL the device opens the session`.
- The same run passed on the branch before the rebase. The packaged app no longer read the device's debug keys from standard input.

## Root cause

- The conflict in `AgentComposition.make` was resolved by rebuilding the function from `main`'s version and adding back what the resolution had in mind. One line the branch had added there, the start of the debug device input, was in neither version.
- No in-process suite reaches that line: it runs when the packaged app launches, and only the end-to-end run launches the packaged app.

## Clues

- A step of the end-to-end run that passed on the branch fails on the rebased one, and no suite changed its verdict.
- The code behind the failing step sits in a file that both branches changed.

## Rules

- **Resolve a conflict in the merged file. Do not replace the file with one side's version.** When one side's structure wins, take the branch's additions to that file from the diff against the merge base, and check that each one is still there.
- **Run the end-to-end slice after two branches are integrated.** It is the only check that reaches the launch path.

## Related

- Related: [[architecture/testing]]
- Related: [[modules/AgentMonitoring/end-to-end-testing]]
- Implemented by: `Sources/SlashVibeApp/Composition/DebugDeviceInputComposition.swift`
- Tests: `Tests/E2E/runner.py` (`./Scripts/testing/run_e2e.sh`)

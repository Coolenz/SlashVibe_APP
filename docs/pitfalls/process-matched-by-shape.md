# A process matched by command shape belongs to every run on the machine

## Symptom

- `Tests/ScriptTests` fails while another test run is on the machine and passes on an idle one. `test_phase_monitor` read a stall report that said `test banner seen` instead of `runner startup`: its "test process" line named the other run's `xctest`.
- The same matching can hide a hang: any `swift-frontend` on the machine passed for this run's build, and the monitor stayed quiet through a real stall.
- The same matching can stamp a hosted phase's ready marker with another run's test host. On a phase timeout or an interrupt the runner then stops that run's host, and this run's host stays.

The first was seen twice in one session. The other two follow from the same code and were not reproduced.

## Root cause

- `phase_monitor.py` matched compilers, test runners and the hosted test host by command shape over every process on the machine (`ps -axo`). Two agent sessions each running a test chain is the normal case on a development machine.
- The hosted test host is the hard one: Xcode launches it out of band (`ppid = 1`), so no check on xcodebuild's process tree can own it.
- The test that pinned the marker gave its fake host the real app's path shape, so a real run on the machine could be the one stamped.

## Clues

- The stall report's "test process" line names a process that belongs to no phase of this run.
- `monitor-heartbeat.txt` keeps updating and no `stall-report.txt` appears, while `ps` shows a compiler working in another directory.

## Rules

- **Judge a run by its own process tree.** The monitor takes compilers and test processes from xcodebuild (`--root-pid`) and its descendants.
- **What Xcode launches out of band is told by the run's build path.** The hosted host runs from this run's build products. The runner passes the project path, or the isolated DerivedData path, and the monitor finds the shared folder by the `info.plist` that records the project path. Without a location it falls back to the path shape and says so on stderr.
- **Give a fake a shape of its own.** A test's fake process is matched by what the test passes (`--derived-data-path` of a folder no real run uses), never by a real run's path.

## Related

- Related: [[architecture/testing]]
- Related: [[pitfalls/swift-concurrency-wait-until-exit-hang]]
- Implemented by: `Scripts/testing/phase_monitor.py`, `Scripts/lib/test-run-common.zsh`
- Tests: `Tests/ScriptTests/test_phase_monitor.py`

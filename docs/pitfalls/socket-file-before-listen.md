# A socket's file exists before the socket listens, and a refused relay exits 0

## Symptom

- A test starts the hook transport, waits for its socket file, then starts the packaged relay. The relay exits 0, and its frame never reaches the card: `the card shows no session`.
- The same test passes on its next launch. It failed three times in about 170 launches: two on an idle machine, one under CPU load.
- The frame left no trace in the lane: the agent log has no `hookLane.ancestry` line for it.

## Root cause

- `HookTransport.ensureListening` binds the socket and then listens. The bind creates the socket's file; `listen` follows on the same thread.
- A relay that connects in between is refused, and takes the path of "SlashVibe is not running": exit 0, no stdout, frame dropped. That exit is the same as the one of a relay that delivered its frame.
- The tests took the file for the listener: the hook lane scenarios and three tests of `AgentHookBridgeRelayTests` waited for the file, then started a relay.
- Holding the gap open for 300 ms reproduced the symptom in four launches of four; with a connection as the readiness check, five of five passed. The natural gap was not caught in a trace: after reading `HookTransport` and `AgentMonitorBridgeIngress`, a thread descheduled between `bind` and `listen` is the one path left from a 0 exit to a missing frame.
- The product meets the same gap at launch and at sign-in. It is microseconds wide and costs one hook event at most, which the provider then handles as it does without the app.

## Clues

- The failure is at the first frame after a start or a resume, never in the middle of a run.
- The relay's exit status is 0 and its stderr is empty.
- The card shows nothing from that frame, and everything from the frames before the resume.

## Rules

- **Read a listener by a connection that succeeds, never by its socket's file.** `UnixSocketProbe.waitUntilTakingConnections(atPath:_:)` connects and closes at once; the transport sees a relay that left without a frame. Precedent: `HookLaneScenario.waitUntilTheLaneTakesConnections`, `AgentHookBridgeRelayTests`.
- **Wait again after a resume.** Suspend unlinks the socket and resume binds a new one; the gap is there each time.
- **Take the relay's exit 0 as "the relay is healthy", not as "the frame arrived".** Only the card says that a frame arrived.

## Related

- Related: [[architecture/testing]]
- Implemented by: `Tests/SlashVibeTests/Support/AgentMonitoring/UnixSocketProbe.swift`
- Tests: `Tests/SlashVibeTests/AgentMonitor/Integration/AgentMonitoringRuntimeTests.swift`
- Tests: `Tests/SlashVibeTests/AppShell/AgentHookBridgeRelayTests.swift`

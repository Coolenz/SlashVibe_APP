# An actor discovers one session twice when two streams deliver it during a suspension

## Symptom

- A session that two list sources both deliver, such as the Claude registry and a GUI store root, gets its presence claim and its jump anchor twice in one round, and a second tail subscription starts on its transcript.
- Nothing reaches that second subscription again: eviction and the compaction rename cancel only the task the ingress stored, and the other one keeps reading until the file disappears.
- In tests it shows as a flaky duplicate. `ClaudeDiscoveryDomainTests.heldTranscriptPrefersResolvedTerminalAnchor` returned one anchor in most runs and two under the load of the full suite.

## Root cause

`ClaudeTranscriptIngress.admit` reads "is this session tracked" and then suspends: the admission gate awaits the reachability probe, and the discovery awaits the anchor resolver, which starts `lsof` and `ps`. An actor serves other messages while a method is suspended. The registry source and each GUI store root are separate streams with a consumer task each, so the second delivery of the same session enters, reads the same "not tracked" and runs the discovery again. Its `startTail` overwrites the stored task, and the first task keeps running.

## Clues

- An actor method has the shape: read state, `await`, write state, start a resource.
- The actor is fed by more than one stream, or by a stream and a tick.
- The duplicate appears under load and disappears in a single-test run.
- `ClaudeTranscriptIngressTests.concurrentDeliveriesOfOneNewSessionDiscoverItOnce` reproduces it without load: two `admit` calls started together.

## Rules

- **Re-read the state after the last `await` and before the write** ([layer-guidance.md, section 6](../architecture/layer-guidance.md#6-concurrency-and-task-lifecycle)). A guard placed before an `await` says nothing about the state after it.
- **Several list sources mean concurrent delivery of one session.** An agent with more than one list source keeps the guard at the end of its discovery; `ClaudeTranscriptIngress.discoverTranscript` and `discoverGuiOnly` are the reference.
- **Reproduce it without load.** Start two deliveries of one new session together (`async let`) and count the claims. A test that needs the load of the whole suite to fail is not a guard.

## Related

- Related: [Concurrency and task lifecycle](../architecture/layer-guidance.md#6-concurrency-and-task-lifecycle)
- Related: [[pitfalls/suspend-resume-silent-death]]
- Related: [[modules/AgentMonitoring/design/read-layer#Unified Admission and Lifecycle]]

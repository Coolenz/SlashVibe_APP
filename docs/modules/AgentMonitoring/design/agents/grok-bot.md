# Grok Bot

How Grok Bot fills in the twelve steps of [the process](../process.md). Grok Bot (`com.anysphere.sand`) has no hooks, no list stream and no public interface. SlashVibe reads only its local cache and treats each bot as one session, whose most recent round of conversation is the current turn. The format was measured on Grok Bot 1.2.3; the mapping is in `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Grok/`.

Most steps are "None" for Grok Bot. Each one says why.

## Facts in

### Hook installation

None. Grok Bot has no hooks and no configuration to change.

### Perception

- **One channel: the desktop app running.** `AgentAppRunningDetector` with the bundle id `com.anysphere.sand` is the probe owner and the only probe ([Process probes](../mechanisms.md#process-probes)), read with the read tick and the liveness tick (`grok.liveness`, every 3 seconds).
- Cards are built only while Grok Bot is running.
- **Channel probe.** The detector is also the channel probe, with one channel: every tracked bot is held by the desktop app while it runs and absent otherwise. `MergingEvidenceSource` lists the bots through `GrokBotIngress.livenessTargets()`, so a bot with no conversation cache yet is covered too (see [Liveness evidence source protocol](../mechanisms.md#liveness-evidence-source-protocol)).

### Discovery

- **Index.** The roster `roster.last-roster` (v4) in `~/Library/Application Support/Grok Bot/sand-client-persistence/*.blob`, read by `GrokBotIngress` every 3 seconds (`grok.cache`). Nothing is parsed while file name, mtime and size are unchanged.
- **Discovery condition.** Grok Bot is running, and the roster row is not hidden or removed in the sidebar.
- **Activity time** is `lastActivityAt`, else `updatedAt`. Only sessions inside the 24-hour window are discovered; a missing activity time skips the row.
- **Anchor at discovery.** Every roster row gets the application anchor (see [User actions](#user-actions)); the surface is `.gui`.
- **Cache directory absent** means not installed or never used: tracked sessions are ended, the end is logged with the number of bots it touched, and no error is raised. An app update that moves the directory while Grok Bot runs is read the same way, because the reader cannot tell the two apart; the bots are discovered again once the reader follows the new path.
- **Eviction.** Over-age eviction runs every 10 seconds through the shared `PersistedSessionOwner` implementation ([unified read layer](../read-layer.md#unified-admission-and-lifecycle)). Nothing is evicted for age while Grok Bot is not running.

### Record reading

The transcript `transcript.replicas.<botId>` (v1) gives the latest turn. `GrokBotTurnProjection` maps it:

| Grok record | Observation |
|---|---|
| `message` with role `user` | New turn: turn key = `requestId`, else `seq:<n>`; prompt = content |
| `send-message` text | In progress = progress; once the bot has answered, completed, with the last reply as completion text |
| Unhandled secret, email, the last form or widget | Completed, with a text stating what is needed (`Secret needed: …`). Domain has no type for "needs a person but has no question"; the user goes back to Grok Bot to handle it |
| Connector, attachment, notice, `event` and unknown kinds | No observation |

- A version or structure mismatch skips the whole tick and keeps the existing cards. It is logged once per reason under `GrokBotIngress` / `grok_cache_format_mismatch`.
- A mismatch in one bot's conversation file skips that bot's turn only.

### Live events

None. Grok Bot sends no live events.

## State

### Reduction

Session = `SessionID(.grokBot, botId)`. The turn key is the message `requestId`, else `seq:<n>`.

### Judgment

A turn carries no process record, because no hook frame starts it, so the zombie-turn check never fires for Grok Bot. A turn ends when its transcript says so.

## Action

### Presentation

None. No prompt display rule.

### User actions

| Request | Capability |
|---|---|
| Approval, question, plan approval | None produced |

**JumpAnchor.** One application anchor per bot, `.application(.grokBot(id:))`, which opens `grokbot://app/v1/agent?id=`.

### Write-back

None. Grok Bot has no write-back channel.

## Runtime

### Side channels

None: no quota, no viewed signal, no token usage.

### Start, pause and exit

- **The switch** is Settings › Agent Connection, on by default and effective at once. There are no hooks to install, so it is not part of the consent set: the value is stored in `agentIntegration.grokBotEnabled` (`HookIntegrationStore.grokBotEnabled`), the data plane reads it through `ProviderDataPlane.readOnlySwitch`, and a change goes through the same `onConsentChanged` callback to start or stop incrementally.
- **Device screen.** Grok Bot uses its own task icon on Screen V6 firmware 0.3.193 and later. See [task providers](../../../Device/links/SV-cdc-display-downlink.md#snapshot-downlink-and-acknowledgement).

## Resources

One row per resident read.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | Grok Bot desktop host (`com.anysphere.sand`) | Discovery gate, GUI liveness evidence | `AgentAppRunningDetector` (bundle id `com.anysphere.sand`) | With the read tick and the liveness tick |
| File | `~/Library/Application Support/Grok Bot/sand-client-persistence/*.blob` (`roster.last-roster` v4, `transcript.replicas.<botId>` v1) | Session discovery, title, latest turn, conversation file fingerprint | `GrokBotIngress` | `grok.cache` 3s; over-age eviction 10s; `grok.liveness` 3s |

Limits: when a bot answers once and keeps working, the cache looks complete and the turn is shown as completed. The device's remote scrolling of the Mac conversation (`HostConversationScroll`) does not support Grok Bot.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Grok/`

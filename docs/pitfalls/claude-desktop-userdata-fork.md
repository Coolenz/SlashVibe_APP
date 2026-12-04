# Claude Desktop userData directory forks by subscription form

## Symptom

- Official-subscription (or third-party-proxy) users run Claude Desktop alongside SlashVibe, yet zero GUI sessions appear on the device and SlashVibe logs no errors — when the GUI session store cannot be read, it degrades silently by design (`available = false`, not treated as an error).
- The CLI session channel (`~/.claude/`) continues working normally.

## Root cause

Claude Desktop (Electron) picks its `userData` root directory from the **login/subscription form** rather than a fixed folder name:

| Directory | Form |
|---|---|
| `~/Library/Application Support/Claude` | Official subscription login (most users) |
| `~/Library/Application Support/Claude-3p` | Third-party provider (`custom-3p`, such as an Anthropic-compatible proxy endpoint) |
| `Claude-dev`, `Claude-dev-3p`, etc. | Unpackaged dev builds (`-dev` appended when `app.isPackaged == false`) |
| Any directory | Forced by `CLAUDE_USER_DATA_DIR` (E2E/dev; not probed) |

The GUI Code session list (`claude-code-sessions/<account>/<org>/local_*.json`) lives directly under the `userData` root, with identical schema and filenames across forms. Claude.app's `index.pre.js` custom-3p switching logic appends `-3p`; both directories can coexist on machines that switched subscription forms, each holding historical sessions. Testing on a machine with only one login form makes it easy to hardcode `Claude` or `Claude-3p` as the sole root, leaving users on the other form completely invisible.

The CLI channel (`claude` CLI and proxies) does not fork: transcripts and the live registry always stay under `~/.claude/` (embedded CLI reads `CLAUDE_CONFIG_DIR` and falls back to `~/.claude/`).

## Clues

```bash
# Inspect --user-data-dir in process arguments to confirm the active form
ps aux | grep -i 'user-data-dir' | grep -i claude
# List Claude userData directories present on this machine
ls ~/Library/Application\ Support/ | grep -i claude
```

The same Claude.app version uses different directories under different login forms, so app version cannot rule out this cause.

## Rules

- **Probe multiple candidate roots for any Claude Desktop file shared across login forms.** Always include both canonical roots (`Claude` and `Claude-3p`, whether or not they exist at launch — missing roots recover via the owner's TTL once created) plus all existing `Claude*` directories (covering dev variants). Implementation: `AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs` creates one `ClaudeGUISessionStoreOwner` per root and deduplicates entries across roots by `cliSessionID`.
- **Pin a single root explicitly when the data exists in only one form.** `ClaudeDesktopUsageCacheReader` (official quota cache) reads only the official `Claude` root: `custom-3p` requests go to a third-party endpoint and produce no `claude.ai` usage responses under `Claude-3p` (contract in [design/agents/claude.md, Quota observation](../modules/AgentMonitoring/design/agents/claude.md#quota-observation-claude-statusline)).

## Related

- Related: [[modules/AgentMonitoring/agent-matrix]]
- Related: [[modules/AgentMonitoring/design/agents/claude]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/AgentMonitorPaths.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Claude/ClaudeGUISessionStoreOwner.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Stats/ClaudeDesktopUsageCacheReader.swift`

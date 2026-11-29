---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - agent-monitor
  - claude-code
---

# 0005 Agent Integration Runtime Plan

## Status

Accepted.

## Context

Claude Code CLI integration persisted two mutually independent sources of truth:

- `AgentIntent` in UserDefaults
- `FeatureFlags.claudeCodeSocketCollector` used for collector registration

After a restart, a test, or an install/repair within the same session, the two could drift, producing an incorrect `broken` health status even when the hook was installed.

Comparable tools solve a similar problem with per-agent intent plus reconcile at startup; SlashVibe keeps the existing `AgentMonitorCoordinator` spine and **intentionally does not auto-install hooks at startup**.

## Decision

1. Each active integration provider persists only `AgentIntegrationIntent` (`slashvibe.agent.<provider>.intent`).
2. At startup, `AgentIntegrationBootstrap` builds an explicit `AgentIntegrationRuntimePlan`.
3. Pass the runtime plan into `DefaultAgentRegistry.makeEnabledCollectors(runtimePlan:)`.
4. The Claude collector is enabled when `intent == installed`; no product-level feature flag is used.
5. The health check is split into artifact checks (hook / config / binary) and runtime checks (collector health, idle collector).
6. Install/repair within the same session hot-starts the collector via `AgentMonitorCoordinator.setClaudeCollectorEnabled(true)`; on the Claude Code side a new session is still needed to trigger the hook.

## Consequences

- Positive: collector registration at startup is deterministic; no intent / flag inconsistency.
- Positive: future hook-based providers can reuse the same bootstrap / coordinator shape.
- Negative: already-running Claude Code sessions do not reload the hook automatically; users need to open a new session.

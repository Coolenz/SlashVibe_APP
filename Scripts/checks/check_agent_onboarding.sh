#!/bin/bash
set -euo pipefail

# Onboarding criterion (docs/modules/AgentMonitoring/design/data-plane.md "Onboarding criterion"): the monitoring path of the
# Application layer carries no agent comparison. An agent difference there is a switch over `AgentProduct`, which the compiler
# checks when an agent is added, or it belongs in the agent's own adapter.
#
# Fails on a `product ==`, `product !=`, `provider ==` or `provider !=` under Sources/SlashVibeApplication/AgentMonitoring outside
# Writeback/. The write-back cluster is named after Codex and is excluded by the criterion until that path is renamed.
#
# Channel verdict rule (docs/modules/AgentMonitoring/design/mechanisms.md "Liveness evidence source protocol"): the verdict
# `silent` comes from one decision, `AgentRead.channelResult`. A channel that reads the agent program's files states the read and
# lets the decision answer.
#
# Fails on a `.silent` under Sources/SlashVibeInfrastructure/AgentMonitoring outside ReadLayer/AgentRead.swift. Comment lines
# are left out of the search.

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT_DIR"
TARGET_DIR="Sources/SlashVibeApplication/AgentMonitoring"
PROBE_DIR="Sources/SlashVibeInfrastructure/AgentMonitoring"

violations=0

while IFS= read -r match; do
  echo "agent onboarding violation: $match" >&2
  violations=$((violations + 1))
done < <(grep -rnE '(product|provider)[[:space:]]*(==|!=)' "$TARGET_DIR" | grep -v '/Writeback/' || true)

if [[ "$violations" -gt 0 ]]; then
  echo "agent onboarding check: $violations comparison(s) of the agent by name under Sources/SlashVibeApplication/AgentMonitoring;" \
       "use a switch over AgentProduct, or move the difference into the agent's adapter" >&2
  exit 1
fi

echo "agent onboarding check passed (no agent comparison in the monitoring path outside Writeback/)."

silent_verdicts=0

while IFS= read -r match; do
  echo "channel verdict violation: $match" >&2
  silent_verdicts=$((silent_verdicts + 1))
done < <(grep -rnE '\.silent\b' "$PROBE_DIR" \
  | grep -v 'ReadLayer/AgentRead.swift' \
  | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)

if [[ "$silent_verdicts" -gt 0 ]]; then
  echo "channel verdict check: $silent_verdicts place(s) write the verdict .silent themselves under $PROBE_DIR;" \
       "state the read as an AgentRead and let AgentRead.channelResult answer" >&2
  exit 1
fi

echo "channel verdict check passed (.silent comes only from AgentRead.channelResult)."

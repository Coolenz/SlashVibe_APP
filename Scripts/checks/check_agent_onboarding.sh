#!/bin/bash
set -euo pipefail

# Onboarding criterion (docs/modules/AgentMonitoring/design/data-plane.md "Onboarding criterion"): the monitoring path of the
# Application layer carries no agent comparison. An agent difference there is a switch over `AgentProduct`, which the compiler
# checks when an agent is added, or it belongs in the agent's own adapter.
#
# Fails on a `product ==`, `product !=`, `provider ==` or `provider !=` under Sources/SlashVibeApplication/AgentMonitoring outside
# Writeback/. The write-back cluster is named after Codex and is excluded by the criterion until that path is renamed.

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT_DIR"
TARGET_DIR="Sources/SlashVibeApplication/AgentMonitoring"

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

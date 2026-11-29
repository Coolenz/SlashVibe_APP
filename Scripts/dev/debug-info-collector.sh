#!/bin/zsh

OUT="$HOME/Desktop/slashvibe-diag-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
AS="$HOME/Library/Application Support"; STORE="$AS/Claude-3p/claude-code-sessions"

# 1) Version and environment (pure metadata)
{
  sw_vers | tail -2; uname -m
  echo "CLAUDE_CONFIG_DIR(shell)=${CLAUDE_CONFIG_DIR:-unset}"
  echo "CLAUDE_CONFIG_DIR(GUI)=$(launchctl getenv CLAUDE_CONFIG_DIR || echo unset)"
  command -v claude >/dev/null 2>&1 && echo "cli=$(claude --version 2>&1 | head -1)"
  for p in "/Applications/Claude.app" "$HOME/Applications/Claude.app"; do
    [ -d "$p" ] && echo "claude-app=$(defaults read "$p/Contents/Info.plist" CFBundleIdentifier) $(defaults read "$p/Contents/Info.plist" CFBundleShortVersionString)"
  done
  for p in "/Applications/SlashVibe.app" "$HOME/Applications/SlashVibe.app"; do
    [ -d "$p" ] && echo "slashvibe-app=$(defaults read "$p/Contents/Info.plist" CFBundleShortVersionString)"
  done
  echo "== processes (truncated to 400 chars, home masked) =="
  ps aux | grep -iE 'claude|slashvibe' | grep -v grep | cut -c1-400 | sed "s|$HOME|<home>|g"
} > "$OUT/10-env-versions.txt" 2>&1

# 2) ~/.claude (counts + field extraction, no content)
{
  echo "== ~/.claude top-level names =="; ls "$HOME/.claude" 2>&1
  echo "projects entries=$(ls "$HOME/.claude/projects" 2>/dev/null | wc -l | tr -d ' ')"
  echo "registry entries=$(ls "$HOME/.claude/sessions" 2>/dev/null | grep -c '\.json$')"
  echo "== registry entrypoint/version (deduplicated) =="
  cat "$HOME/.claude/sessions/"*.json 2>/dev/null | grep -oE '"(entrypoint|version)":"[^"]*"' | sort | uniq -c
  echo "slashvibe-hook entries in settings=$(grep -c 'slashvibe-claude-managed' "$HOME/.claude/settings.json" 2>/dev/null)"
} > "$OUT/20-claude-config.txt" 2>&1

# 3) GUI repo (structure + counts + one date, no content)
{
  echo "== directories under AS containing claude =="; ls "$AS" 2>/dev/null | grep -i claude
  echo "== store directory tree (UUIDs masked, truncated to 30 lines) =="
  find "$STORE" -maxdepth 2 2>&1 | head -30 \
    | sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<uuid>/g'
  TOTAL=$(find "$STORE" -name 'local_*.json' 2>/dev/null | wc -l | tr -d ' ')
  WITHKEY=$(find "$STORE" -name 'local_*.json' -print0 2>/dev/null | xargs -0 grep -l '"cliSessionId"' 2>/dev/null | wc -l | tr -d ' ')
  WITHTIME=$(find "$STORE" -name 'local_*.json' -print0 2>/dev/null | xargs -0 grep -l '"lastActivityAt":[0-9]' 2>/dev/null | wc -l | tr -d ' ')
  echo "local_*.json total=$TOTAL with cliSessionId=$WITHKEY with numeric lastActivityAt=$WITHTIME"
  MAXMS=$(find "$STORE" -name 'local_*.json' -print0 2>/dev/null | xargs -0 grep -oh '"lastActivityAt":[0-9]*' 2>/dev/null | grep -oE '[0-9]+' | sort -rn | head -1)
  [ -n "$MAXMS" ] && echo "latest session activity=$(date -r $((MAXMS/1000)) '+%Y-%m-%d %H:%M:%S')"
  echo "CoWork entries=$(ls "$AS/Claude-3p/local-agent-mode-sessions" 2>/dev/null | wc -l | tr -d ' ')"
} > "$OUT/30-claude-gui-store.txt" 2>&1

# 4) SlashVibe's own state (our own files, home masked)
{
  sed "s|$HOME|<home>|g" "$AS/SlashVibe/hook-manifest.json" 2>&1 | head -60
  echo "== state =="; ls "$AS/SlashVibe/AgentMonitor/state" 2>&1
  ls -la "$AS/SlashVibe/hook-relay" 2>&1 | awk '{print $5, $9}' | sed "s|$HOME|<home>|g"
} > "$OUT/40-slashvibe-state.txt" 2>&1

# 5) Our unified log (48h, info level)
log show --last 48h --info \
  --predicate 'subsystem == "com.slashvibe.desktop" AND category IN {"agent","stats"}' \
  > "$OUT/50-slashvibe-unified.log" 2>&1

tar -czf "$OUT.tar.gz" -C "$OUT" . && rm -rf "$OUT"
echo "Done, please send back: $OUT.tar.gz"

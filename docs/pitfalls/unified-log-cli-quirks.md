# macOS unified logging: zsh log builtin shadowing, level persistence, and Logger.warning mapping

## Symptom

- Running `log stream` or `log show` in zsh (including `#!/bin/zsh` scripts) fails with `too many arguments` or outputs nothing, while the identical command works in bash.
- Checking history with `/usr/bin/log show --last 1h` misses `.debug` logs and often misses `.info` logs even though they show up in Console.app or a live `stream`, making it look as if the code never logged.
- Non-fatal events logged via `Logger.warning` appear as type `E` (Error), indistinguishable from `Logger.error`.

## Root cause

- **The zsh `log` builtin shadows `/usr/bin/log`.** zsh ships a `log` builtin for login/logout watching (`man zshbuiltins`) that takes precedence over `PATH`, intercepting arguments intended for the unified logging CLI.
- **Unified logging persists entries by level.** `Default` (`notice`) and `Error` (`warning`, `error`) persist to disk; `Info` goes to an in-memory ring buffer by default (absent from `log show` without `--info`); `Debug` is never persisted and only appears in a live stream opened with `--level debug`. In addition, `SlashVibeLog` omits `.debug` entries in Release builds.
- **`os_log` has no dedicated warning level.** Swift `Logger.warning` maps to `OSLogType.error`, persisting with type `E` identically to `Logger.error`. Only `Logger.notice` maps to `OSLogType.default` (`Df`).

## Clues

- `zsh -c 'type log'` prints `log is a shell builtin`, whereas bash resolves `/usr/bin/log`.
- Visible in live `stream` yet missing from `log show` means the log level is not persisted, not that the log call did not execute.
- In `/usr/bin/log show --style compact`, the `Ty` column reports `Df` (`notice`), `E` (`warning` / `error`), and `I` (`info`, when `--info` is passed).

## Rules

- **Always call `/usr/bin/log` by absolute path (or `command log`) in zsh sessions and `#!/bin/zsh` scripts.**
- **Start a live stream before reproducing debug or info issues.** Run `./Scripts/dev/dev_log.sh [category ...]` (which wraps `/usr/bin/log stream --level debug`); use `/usr/bin/log show` to look up persisted `notice` and `error` history. Release builds emit no `.debug` logs.
- **Use `LogLevel.notice` (`Logger.notice`) for facts that must persist without counting as errors.** Both `LogLevel.warning` and `LogLevel.error` persist as errors.

## Related

- Implemented by: `Scripts/dev/dev_log.sh`
- Implemented by: `Sources/SlashVibeDomain/Shared/Logging/LogLevel.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Logging/SlashVibeLog.swift`

---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: SlashVibeApp
tags:
  - ui
  - settings
  - swiftui
---

# Settings Screen State

## Current implementation

The `SlashVibeApp` Settings sheet uses a lightweight **Intent → Effect → Commit**, avoiding multiple synchronous publishes during macOS `NSHostingView` layout.

### Layers

| Layer | Responsibility | Example |
|----|------|------|
| View | Render `UIState` and send actions | `ClaudeCodeIntegrationSettingsView` |
| Screen model | Run effects inside a `Task`, merge loading/error + coordinator snapshot | `ClaudeIntegrationSettingsModel` |
| Application coordinator | Domain side effects + a **single** snapshot publish | `AgentIntegrationCoordinator.claudeSnapshot` |
| Diagnostics | Audit log; decoupled from sheet layout, written later | `scheduleIntegrationDiagnostic` |

### Data flow

```mermaid
sequenceDiagram
    participant View
    participant Model as ScreenModel
    participant Coord as AgentIntegrationCoordinator
    participant Diag as DiagnosticsCoordinator

    View->>Model: perform(.install)
    Note over View: button action returns immediately
    Model->>Model: uiState.isWorking = true
    Model->>Coord: installHooks()
    Coord->>Coord: publishClaude(snapshot)
    Model->>Model: uiState = synced(coordinator)
    Coord-->>Diag: Task defers recordDiagnostic
```

### Claude Code integration

- The meta of the Claude row on the Settings home page is cached with `@State claudeIntegrationMeta`; synced when the sheet **closes** / `onAppear` / before opening, and **frozen while the sheet is open** (the parent row layout does not change because of coordinator publishes).
- `agentIntegration` / `diagnostics` are **not** forwarded to `AppServices`; Settings uses `.onReceive(agentIntegration.objectWillChange)` and syncs meta only when the sheet is closed.
- Inside the sheet, `ClaudeIntegrationSettingsModel` is used; `perform` does `await Task.yield()` before running the effect.
- After install / repair succeeds, the Claude socket collector is hot-started immediately; on the Claude Code side a new session must be opened to trigger the hook.

### Login (Sidebar account row)

- The meta of the Sidebar account row is cached with `@State accountLabel` / `isLoggedInDisplay`; synced when the sheet **closes** / `onAppear` / before opening, and **frozen while the sheet is open** (the parent row layout does not change because of `BrowserSignInStore` publishes).
- `credentials` is still forwarded to `AppServices` (cross-tab, low frequency); the freeze only protects the sidebar row and the sheet from live-binding to the same mutable source at the same time.
- Inside the sheet, `SlashVibeLoginSheet` runs login/logout with a `Task`; the parent row syncs with `.onReceive(credentials.objectWillChange) { guard !showLoginSheet }`.

## Core contract

- For one user action, the coordinator publishes `claudeSnapshot` **at most once**.
- While the sheet is open, the **parent Settings page does not relayout because of integration/diagnostic changes**.
- The screen model completes the effect inside a `Task`; after the effect ends, **one** `uiState` commit (including the loading/error terminal state).
- The diagnostic ring buffer is not treated as a synchronous dependency of sheet layout; the hook event area can simply be synced from the coordinator/diagnostics when the effect completes.

## When adding a Settings interaction

1. Define `*UIState` + `*SettingsAction`.
2. Create `*SettingsModel` (`SlashVibeApp/Features/Settings/Integrations/`).
3. If the Application layer needs multiple fields to change together, add or extend a **snapshot struct**; do not fire several `@Published` in a row.
4. Add Swift Testing: single snapshot publish, async model update.

## Related

- Related: [[modules/SlashVibeApp/overview]]
- Implemented by: `Sources/SlashVibeApp/Features/Settings/SettingsAgentIntegrationSection.swift`
- Implemented by: `Sources/SlashVibeApp/Features/Settings/AgentIntegrationToggleList.swift`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`

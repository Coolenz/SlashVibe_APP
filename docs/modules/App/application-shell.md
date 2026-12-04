# ApplicationShell

`ApplicationShell` is the **sole lifecycle owner** of the SlashVibe macOS executable layer. It manages three independent concerns uniformly:

| Concern | State | Meaning |
|---------|------|---------|
| Process | `running` / `terminating` | Whether the app is quitting |
| Presentation form | `menuBarOnly` / `foreground` | Whether it appears in the Dock / ⌘+Tab (driven by the window lifecycle) |
| Permissions | Screen-recording monitor + relaunch after a grant | Restarts the process so a grant takes effect (see [permissions](permissions.md)) |

The main window is a SwiftUI `Window(id: "home")` Scene hosting `AppRootView`, not an AppKit `NSWindowController`.

Entry points: [`ApplicationShell.swift`](../../../Sources/SlashVibeApp/AppShell/ApplicationShell.swift), [`ActivationPolicyController.swift`](../../../Sources/SlashVibeApp/AppShell/ActivationPolicyController.swift).

## Source of truth and boundaries

- **Activation policy** (`NSApp.setActivationPolicy`) may be modified only by `ApplicationShell.applyActivationPolicy`; the trigger source is `ActivationPolicyController` (AccountPilot mode), and flipping it inside a MenuBarExtra button action is **forbidden**.
- The **menu bar** is hosted by SwiftUI `MenuBarExtra(.window)` with `StatusBarRootView`; opening the main window uses `openWindow(id: "home")` + `NSApp.activate`.
- The **SwiftUI `@main App`** declares `MenuBarExtra` and `Window`; `AppDelegate` handles URL open, reopen, and terminate.
- **Permissions**: `finishLaunching()` starts the screen-recording monitor, and a grant relaunches the process through `PermissionRelaunchGate` so the permission takes effect.

`AppCompositionRoot` / `AppDependencies` create and hold the coordinators and overlay controllers.

## Startup flow

```text
Launch
  finishLaunching() → menuBarOnly (.accessory)
  ActivationPolicyController.start()
  MenuBarExtra label mounted → HomeAutoOpener.onAppear → openWindow(id: "home") + activate
  → Window didBecomeKey → ActivationPolicyController → foreground (.regular)

Open main window (MenuBarExtra popover / Dock reopen)
  openWindow(id: "home") + activate
  → Window didBecomeKey → ActivationPolicyController → foreground (.regular)

User closes the main window (click ✕)
  willClose → ActivationPolicyController → menuBarOnly (.accessory)

Quit (popover / ⌘Q)
  quit() → terminating → dismissOverlayTransientPresentation() → await onQuit → NSApp.terminate()
  * The quit path never demotes and does not rely on side effects of windowWillClose
```

Cold-start auto-open of the window is implemented by `HomeAutoOpener` (attached to the `MenuBarExtra` label, calling `openWindow` in `.onAppear`): the label is the earliest SwiftUI surface mounted at startup, where `@Environment(\.openWindow)` is available. The notification path (`HomeWindowOpener`) has no mounted receiver at cold start, so it serves the warm path once the window scene has mounted. Auto-open happens once, recorded by `ApplicationShell.didAutoOpenHomeWindow`, so label recreation does not open it again. Active opens from the menu bar / Dock do not go through this cold-start path.

`applicationShouldTerminate` returns `.terminateNow` after cleanup completes. A termination the system initiates (Apple Event, Dock Quit, logout) returns `.terminateCancel` on its first pass while cleanup is unfinished, enters the same async cleanup entry, and is re-issued after it completes; the app's own quit entries (popover, ⌘Q) call `quit()` directly. Do not enter the nested event loop of `.terminateLater` from a MainActor Task and then wait for another MainActor Task to clean up, to avoid quit tasks waiting on each other.

## Behavior contract

The following are user-perceivable behavior constraints:

- **Cold start**: after finish launching, the home window opens automatically (onboarding incomplete → onboarding flow; onboarding complete → workbench, even when signed out, with sign-in accessible from the sidebar account menu).
- **Foreground presentation**: when the home window is visible it enters foreground (`.regular`) and ⌘+Tab can switch back; driven by `ActivationPolicyController` observing the window lifecycle, and synchronously flipping the activation policy inside a MenuBarExtra action is **forbidden**.
- **Closing the window does not quit**: the user clicks home window ✕ → menu-bar-only (`.accessory`), and the process keeps running.
- **Quit**: any supported quit entry (popover, ⌘Q) → the process terminates; it is **not** merely closing the window or demoting.
- **Dock reopen**: activating from the Dock when there is no visible window → opens the home window.
- **Transient overlay**: the recording pill and the debugging Agent Island (toggled in Settings › Developer, off by default) appear without activating the app or raising the home window; the panel never takes key focus on its own.

## Current constraints

- `LSUIElement = true` in `Config/Info.plist` is unchanged; Dock / ⌘+Tab are obtained through `.regular` driven by window visibility.
- macOS 13–14: `MenuBarExtra` must be the first Scene in `body` to avoid an empty window popping up at startup; at cold start `HomeAutoOpener` (label `.onAppear`) explicitly opens the home Window by calling `openWindow(id: "home")` (SwiftUI `SceneBuilder` does not support `if #available`, so `.defaultLaunchBehavior(.presented)` cannot be used conditionally under deployment 13).
- Before `quit()`, the Shell uniformly dismisses AppKit sheets and high-level panels.
- `NSPanel` overlays (recording / Agent Island / window-switch preview) are excluded from the policy computation and do not count as the main window.
- **Transient overlay presentation ≠ App activation**: overlays are `.nonactivatingPanel` by default; an automatic show may order the panel front with `orderFrontRegardless`, but must not `makeKey`, and a snapshot refresh must neither re-order the panel nor make it key. The Agent Island question field takes text by making the panel key on a user click. Do not use `NSApp.hide` / suppress flags to mask a wrong activation path.

## Out of scope

- Business state of voice, Agent, hardware etc. (see each Coordinator).
- Presentation logic of recording overlays and `NSPanel`-type overlays (still managed by their own controllers); the Shell only cleans up transient presentations still hanging around at quit.
- Overlay content and session semantics (see Agent Island / recording controllers).

## Related

- Related: [[modules/App/overview]]
- Implemented by: `Sources/SlashVibeApp/AppShell/ApplicationShell.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/ActivationPolicyController.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/SlashVibeApp.swift`
- Implemented by: `Sources/SlashVibeApp/StatusBar/StatusBarExtraContent.swift`

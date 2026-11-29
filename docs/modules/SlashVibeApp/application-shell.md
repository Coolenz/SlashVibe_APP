---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: SlashVibeApp
tags:
  - app-shell
  - macos
  - lifecycle
---

# ApplicationShell

## Current implementation

`ApplicationShell` is the **sole lifecycle owner** of the SlashVibe macOS executable layer. It manages three mutually independent concerns uniformly:

| Concern | State | Meaning |
|---------|------|------|
| Process | `running` / `terminating` | Whether the app is quitting |
| Presentation form | `menuBarOnly` / `foreground` | Whether it appears in the Dock / ⌘+Tab (driven by the window lifecycle) |
| Main window | SwiftUI `Window(id: "home")` | Workbench Scene, hosting `AppRootView` |

Entry points: [`ApplicationShell.swift`](../../../Sources/SlashVibeApp/AppShell/ApplicationShell.swift), [`ActivationPolicyController.swift`](../../../Sources/SlashVibeApp/AppShell/ActivationPolicyController.swift).

## Source of truth and boundaries

- **Activation policy** (`NSApp.setActivationPolicy`) may be modified only by `ApplicationShell.applyActivationPolicy`; the trigger source is `ActivationPolicyController` (AccountPilot mode), and flipping it inside a MenuBarExtra button action is **forbidden**.
- The **main window** is a SwiftUI `Window` Scene, not an AppKit `NSWindowController`.
- The **menu bar** is hosted by SwiftUI `MenuBarExtra(.window)` with `StatusBarRootView`; opening the main window uses `openWindow(id: "home")` + `NSApp.activate`.
- The **SwiftUI `@main App`** declares `MenuBarExtra`, `Window` and `Settings`; `AppDelegate` handles reopen / terminate.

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

Cold-start auto-open of the window is implemented by `HomeAutoOpener` (attached to the `MenuBarExtra` label) calling `openWindow` in `.onAppear` -- the label is the earliest SwiftUI surface mounted at startup, and `@Environment(\.openWindow)` is available; the notification path (`HomeWindowOpener`) has no mounted receiver at cold start and is unreliable, used only when the window already exists such as a Dock reopen. Active opens from the menu bar / Dock do not go through this cold-start path.

`applicationShouldTerminate` returns `.terminateNow` after cleanup completes. The first quit from a native menu / Apple Event first returns `.terminateCancel`, enters the same async cleanup entry, and re-initiates quit after it completes. One must not enter the nested event loop of `.terminateLater` from a MainActor Task and then wait for another MainActor Task to clean up, to avoid quit tasks waiting on each other.

## Behavior contract

The following are user-perceivable behavior constraints (the former OpenSpec `app-shell` has been migrated into this document):

- **Cold start**: after finish launching, the home window opens automatically (signed in → workbench, signed out → sign-in surface).
- **Foreground presentation**: when the home window is visible it enters foreground (`.regular`) and ⌘+Tab can switch back; driven by `ActivationPolicyController` observing the window lifecycle, and synchronously flipping the activation policy inside a MenuBarExtra action is **forbidden**.
- **Closing the window does not quit**: the user clicks home window ✕ → menu-bar-only (`.accessory`), and the process keeps running.
- **Quit**: any supported quit entry (popover, ⌘Q) → the process terminates; it is **not** merely closing the window or demoting.
- **Dock reopen**: activating from the Dock when there is no visible window → opens the home window.
- **Transient overlay**: the recording pill etc. shown automatically and the debugging Agent Island (toggled in Settings › Developer, off by default) use a nonactivating panel; they must not activate the app or raise the home window because of a snapshot refresh.

## Current constraints

- `LSUIElement = true` in `Info.plist` is unchanged; Dock / ⌘+Tab are obtained through `.regular` driven by window visibility.
- macOS 13–14: `MenuBarExtra` must be the first Scene in `body` to avoid an empty window popping up at startup; at cold start `HomeAutoOpener` (label `.onAppear`) explicitly opens the home Window by calling `openWindow(id: "home")` (SwiftUI `SceneBuilder` does not support `if #available`, so `.defaultLaunchBehavior(.presented)` cannot be used conditionally under deployment 13).
- Before `quit()`, the Shell uniformly dismisses AppKit sheets and high-level panels.
- `NSPanel` overlays (recording / Agent Island / window-switch preview) are excluded from the policy computation and do not count as the main window.
- **Transient overlay presentation ≠ App activation**: overlays such as Agent Island / recording are `.nonactivatingPanel` by default; automatic show and snapshot refresh must not `makeKey` and must not `orderFrontRegardless` for the sake of refreshing. Only when the user clicks into the Island question freeform may the panel become key. Do not use `NSApp.hide` / suppress flags to mask a wrong activation path.

## Out of scope

- Business state of voice, Agent, hardware etc. (see each Coordinator).
- Presentation logic of recording overlays and `NSPanel`-type overlays (still managed by their own controllers); the Shell only cleans up transient presentations still hanging around at quit.
- Overlay content and session semantics (see Agent Island / recording controllers).

## Related

- Authority: [[modules/SlashVibeApp/overview]]
- Related: [[modules/SlashVibeApp/overview]]
- Implemented by: `Sources/SlashVibeApp/AppShell/ApplicationShell.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/ActivationPolicyController.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/SlashVibeApp.swift`
- Implemented by: `Sources/SlashVibeApp/StatusBar/StatusBarExtraContent.swift`

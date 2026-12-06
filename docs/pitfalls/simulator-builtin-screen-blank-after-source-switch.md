# Simulated device window: the built-in screen stays blank after switching back from a plugin

After key 4 switches from the plugin picture back to the built-in source, the simulated device window shows black for as long as the board is at rest: the rebuilt screen view starts without a picture, and the firmware rendering library hands out a frame only when something was redrawn.

## Symptom

- In the simulated device window, press key 4 to show the plugin picture, then press key 4 again to return to the built-in source. While the board is at rest, the built-in screen stays black.
- The next board change or the next input brings the picture back.
- Only a build that carries the firmware rendering library (`build_app.sh --firmware-screen`) shows it. The real device shows its picture again as soon as it leaves streaming.

## Root cause

"No redraw this tick" means the same thing on both sides: the picture is unchanged. The two sides differ in where the unchanged picture stays. On the device it stays in the panel's framebuffer, which the hardware keeps scanning. In the simulated device window it stays in a view, and a view that holds no picture draws black.

- `nm_screen_frame` (`Scripts/firmware-screen/bridge.m`) returns pixels only for a tick in which something was redrawn; in every other tick it returns `NULL` (`if(!dirty) return NULL;`).
- The picture was kept in the screen view's `image` property. Key 4 switches the display source, `DeviceWindowSlotScreen` (`DeviceWindowPanel.swift`) changes branch, and the built-in screen view is destroyed together with its picture. The rebuilt view starts with no picture. With the board at rest the rendering library redraws nothing, so no frame reaches it.
- The simulated side had no counterpart of the firmware's own step for leaving streaming. `restore_monitor` (`components/sv_streaming/streaming.c` in the SlashVibe_Screen repository) invalidates the whole screen and calls `lv_refr_now`, which forces one full redraw. `SimulatedDeviceDisplaySink.deactivate()` (`SimulatedDeviceDisplaySink.swift`) only reports that the device left streaming.

## Clues

- The screen is black only while the board is at rest, and recovers at the next change or input: the rendering library is alive and the window's timer is running; only the picture is missing.
- Judge only a board at rest. While the rendering library still redraws, the next frame reaches the rebuilt view by itself and hides the problem, so a board that animates cannot show it. An all-idle board, one whose sessions all finished more than an hour ago, yields 0 frames per second at rest.
- The black screen starts at the moment the display source switches, because the switch rebuilds the screen view. When a picture disappears right after a change that rebuilds its view, look for what was kept inside that view.

## Rules

- Every consumer of `nm_screen_frame` keeps the picture it showed last outside the lifetime of the view that draws it. `NULL` means the picture is unchanged, and the consumer needs that picture to keep showing it (`DeviceWindowBuiltinFrame.swift`).
- A screen view that joins the window with a kept picture takes one frame synchronously, before its first draw, and falls back to the kept picture when the rendering library returns none. A frame taken only at the first timer tick would show a board change made while the plugin was on screen one frame late.
- Without a kept picture the view takes nothing. When the window is first shown, the screen view joins the window before the mirror session starts (`DeviceWindowPanel.present`), and a frame taken at that moment shows the board of the Settings preview.
- Discard the kept picture when the rendering library is handed to another client. From then on the rendering library draws that client's board (`DeviceWindowPanel.orderOut`).
- While the plugin is on screen, nothing may call `nm_screen_frame`. The rendering library draws only inside that function, so the kept picture stays current only while nothing advances the library in the meantime. A second caller, such as a preview that keeps polling, moves the library on to a newer picture, and the rebuilt view then shows the kept picture until the next redraw.
- When reviewing the simulator, compare what each part of the real device guarantees to the outside, rather than its code paths. The device guarantees that the last picture stays on screen; the simulator has to give the same guarantee by its own means.

## Related

- Implemented by: `Sources/SlashVibeApp/Features/DeviceWindow/DeviceWindowBuiltinFrame.swift`
- Tests: `Tests/SlashVibeTests/Device/DeviceWindowBuiltinFrameTests.swift`

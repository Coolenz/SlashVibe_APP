# SwiftUI Canvas single-fill multi-subpath tile artifact on wide canvases

## Symptom

- In the Records playback waveform, the first half renders cleanly (2 px bars, 2 px gaps); starting near `x ≈ 512 px` (roughly bar 129), each bar gains an extra solid 1 px column on its left edge (3 px bars, 1 px gaps), making the second half look wider, denser, and blurred.
- The extra column matches the bar's exact color and brightness, with uniform height independent of bar amplitude.
- Collapsing and re-expanding varies the exact pattern slightly while keeping the split near `512 px`.
- Independent of audio content: synthetic constant data reproduces the artifact at the same boundary.

## Root cause

The macOS on-screen rendering pipeline has a coverage bug when a single `context.fill` submits a `Path` with many subpaths: in tiles at `≥ 512 px`, rounded-rectangle subpaths past the threshold cover one extra pixel column on the left. A fixed pixel boundary points directly to the rendering layer rather than data aggregation or geometry alignment.

Measured bounds (macOS 26.5 SDK, 1x external display, 2560×1440; 2x Retina untested):

- Filling 128 subpaths in one `Path` renders cleanly; filling 219 subpaths triggers the extra column from bar 129 onward.
- Rendering the exact same `Path` offscreen with `ImageRenderer` (CoreGraphics) is pixel-clean.
- Rows present in the initial layout render cleanly; conditionally inserted rows (such as an expanded playback row) reproduce consistently regardless of animations or data arrival order.
- `Canvas(opaque:)`, `drawingGroup()`, `geometryGroup()`, `rendersAsynchronously`, and integer-pixel alignment all have no effect — the trigger is subpath count per `fill`, not compositing mode or subpixel phase.

## Clues

- An artifact beginning at a fixed pixel offset near a multiple of `512` indicates a rendering tile or batch boundary; inspect the rendering layer before modifying data or geometry.
- Extra pixels sharing the shape's exact fill color come from that `Path`'s coverage; only suspect overlay bleed (progress highlight, cursor, or another view) when colors differ.
- Separate rendering bugs from geometry bugs with an offscreen control: render the same `Path` via `ImageRenderer`; clean offscreen plus broken on-screen confirms a rendering-pipeline defect.
- Minimal reproduction needs only a conditionally inserted row and synthetic data — no real audio or animations.
- Capture screenshots at native display resolution: scaled or zoomed captures add resampling artifacts; confirm dimensions with `sips -g pixelWidth` against `system_profiler SPDisplaysDataType` before measuring pixels.

## Rules

- **Batch repeated geometry subpaths in `Canvas` `fill` calls to at most 64 subpaths per batch** (see `RecordsAudioWaveform.swift`).
- **Keep safety margin below the measured threshold (64 rather than 128).** The threshold was observed on one machine and OS version; 64-subpath batching matches single-fill output in unaffected areas within minor anti-aliasing differences, whereas per-bar fills introduce edge shifts across every bar.
- **Verify renderer workarounds on-screen with an A/B check before merging** instead of guessing with compositing modifiers (`opaque`, `drawingGroup()`, etc.).

## Related

- Implemented by: `Sources/SlashVibeApp/Features/Records/RecordsAudioWaveform.swift`

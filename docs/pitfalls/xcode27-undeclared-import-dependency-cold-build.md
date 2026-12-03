# Xcode 27 cold build fails on tool targets with undeclared import dependencies

## Symptom

- Clean (cold-cache) full CLI builds (`./Scripts/build/build_app.sh`) fail deterministically on CLI tool targets (such as `slashvibe-device-bridge` or `slashvibe-device-runtime`) in both Debug and Release with the error chain:
  `Clang dependency scanning failure ... <Framework>.framework/Modules/module.modulemap: header '<Framework>-Swift.h' not found` → `could not build module '<Framework>'` → `Unable to resolve module dependency`.
- Warm-cache builds (`dev.sh`, Xcode GUI, routine incremental builds) succeed on the same checkout and machine.
- `./Scripts/testing/run_tests.sh` (`build-for-testing`) also passes because tool targets are outside the test build graph.

## Root cause

A tool target's Swift sources import an in-project framework without declaring that framework as a direct `Target Dependency` in `SlashVibe.xcodeproj/project.pbxproj`.

Xcode 27's explicit module build (`-explicit-module-build`) passes explicit module paths from the build graph only along declared dependency edges. An import without a declared edge falls back to scanning the products directory (`-F` / `-I Build/Products/<config>`). In a cold build, the newly assembled framework product contains only `Modules/module.modulemap` (no `.swiftmodule`) and an empty `Headers/` directory (no `-Swift.h`), so Clang dependency scanning fails immediately on the missing header referenced by the modulemap.

Warm caches hide the bug because leftover `.swiftmodule` and `-Swift.h` files from earlier builds remain in the products directory, which is enough for the scanner to pass.

Ruled-out hypotheses: setting `SWIFT_INSTALL_OBJC_HEADER=YES` has no effect (no matching `CpHeader` task appears in the build graph), adding `-destination` to `build_app.sh` is unrelated, and retrying fails identically (not a parallel race).

## Clues

- All three signals together identify the cause: fails only on a tool target, fails only on a cold cache, and reports `could not build module` with `-Swift.h not found`.
- Inspect the failed build's products directory: `<Framework>.framework/Headers/` is empty and `Modules/` holds only `module.modulemap`.
- Diff each target's in-project Swift `import` set against its `PBXTargetDependency` list in `project.pbxproj`; any missing edge is the defect.

## Rules

- **Declare every imported in-project framework in the target's `Target Dependencies` in Xcode** (for example, `SlashVibeDeviceBridge → SlashVibeDeviceProtocols` and `SlashVibeDeviceRuntime → SlashVibeDeviceRuntimeCore / SlashVibeDeviceProtocols / SlashVibeDomain`).
- **Audit the `import` × target-dependency matrix whenever adding a new tool target or a new in-project `import` to an existing target.**
- **Verify dependency fixes with a cold build** (a warm rebuild proves nothing):

```bash
rm -rf .build/xcode-derived-data && ./Scripts/build/build_app.sh dev
```

## Related

- Related: [[architecture/layer-guidance]]
- Implemented by: `Scripts/build/build_app.sh`

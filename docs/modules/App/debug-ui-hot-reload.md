# Debug SwiftUI UI Hot Reload

InjectionIII is enabled only in Debug; Release does not load the injection library and carries no listener or disable-library-validation entitlement (`com.apple.security.cs.disable-library-validation`).
Install it from the official [InjectionIII](https://github.com/johnno1962/InjectionIII) to `/Applications/InjectionIII.app`.

First quit SlashVibe, then run on the current development branch:

```sh
./Scripts/dev.sh --hot
```

The first run builds and installs the full development app to `/Applications/SlashVibe.app`; after that, editing a supported SwiftUI `body` and saving the file updates the running window. Injection recompiles the changed UI file, not the whole app; it does not quit the process, clear TCC, rebuild business coordinators, or clear sign-in, language, and onboarding progress. When there is no team development certificate you can explicitly use `SIGNING_IDENTITY=- ./Scripts/dev.sh --hot` for temporary integration testing; that first ad-hoc build still cannot be guaranteed to inherit the old bundle's permissions.

The hot-reload launch configuration is stored in the Debug preference `debug.uiHotReload.environment`, so a normal relaunch of the development app can keep connecting to the service; InjectionIII must still be running and watching this project. Setting `SLASHVIBE_UI_HOT_RELOAD=0` explicitly disables injection for this launch. An app restart triggered by authorization also keeps the environment configuration.

## Supported Scope

- Main window pages (Dashboard, Records, Dictionary, Plugins, Settings), sign-in, onboarding, and the voice capsule are wired to presentation invalidation.
- Only the SwiftUI `body` getter is interposed; the whole package's Swift symbols are not interposed, to prevent outlined helper symbols from causing launch crashes.
- New types / stored properties, initialization flows, pure helpers, Shape.path, shared font / color tokens, and Application / protocol changes still need a normal incremental build and a relaunch. Do not treat a source file change that was not injected as already updated in the running app.
- TCC is not reset by default. Use `SLASHVIBE_RESET_TCC=1` only when you explicitly want to re-verify authorization. A fixed signature remains the precondition for reusing permissions across full builds.
- Do not publish a Debug injection build as an official Release, and do not change the production signing policy or system security settings.

The activity log of the Xcode 26 CLI may lack the app frontend commands. `Scripts/capture_hot_ui_commands.py` captures the commands from the stdout of an actually successful Debug build and writes a dedicated gzip compile cache for InjectionIII; that file is not a test result. It fails explicitly when the build fails or there is no injectable frontend command. `INJECTION_DERIVED_DATA` points to the parent directory that contains the DerivedData subdirectory.

## Verification

Record the PID and the binary hash; temporarily change the Dashboard title and save; check the injection log, the actual change in the app's title, and the restoration. During this the PID, the app binary, and the permissions stay unchanged. Merely saving the file, or merely printing that injection succeeded, does not count as visual acceptance.

Standalone voice UI preview: `SLASHVIBE_UI_PREVIEW=voice-capsule ./Scripts/dev.sh --hot`. This contains only clearly labeled UI fixtures, and does not start recording or write real records.

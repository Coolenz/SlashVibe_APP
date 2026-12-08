# SlashVibe App

> **SlashVibe is on Kickstarter.** Back the device before the campaign ends on December 10: [https://www.kickstarter.com/projects/loda/slashvibe](https://www.kickstarter.com/projects/loda/slashvibe) <!-- TODO(marketing): add the GitHub referral tag to this link; after Dec 10 point it to late pledges or the website -->

The macOS companion app for the SlashVibe device. It connects to the device over USB, turns your voice into text, shows the status of your AI coding sessions on the device screen, and runs plugins.

> **Status:** early open-source release. Interfaces may still change before 1.0.

## What it does

- **Device service** — talks to the SlashVibe screen over USB-C: sends frames, receives button, joystick and audio input, updates firmware.
- **Voice input** — records from the device microphones and types the text at your cursor. Choose the recognition service in Settings: SlashVibe Cloud (requires signing in with a SlashVibe account), or a speech recognition plugin that connects to a service of your choice (no sign-in needed). See [`docs/modules/VoiceInput/custom-speech-guide.md`](docs/modules/VoiceInput/custom-speech-guide.md) and the examples in [`Examples/speech-plugins/`](Examples/speech-plugins/).
- **AI session monitor** — follows sessions from Claude Code, Codex and other coding agents on your Mac and shows what needs your attention on the device.
- **Plugins** — runs plugins that use the screen, buttons, joystick and audio. The plugin interface is a **preview** and may change. See [`sdk/README.md`](sdk/README.md) for the SDK, guide and templates.

## Build from source

Requirements:

- A Mac with Apple Silicon, macOS 13 or later
- Xcode 26 or later, with the Swift 6 toolchain
- A SlashVibe device for the device screen, keys and joystick. Without one, use the [simulated device](#simulated-device).

```sh
git clone https://github.com/SlashVibeTeam/SlashVibe_APP.git
cd SlashVibe_APP
open SlashVibe.xcworkspace
```

Select the `SlashVibe` scheme and run. Set your own development team under *Signing & Capabilities*, or build from the command line with ad-hoc signing:

```sh
SIGNING_IDENTITY=- ./Scripts/build/build_app.sh --local-signing
```

Run the tests:

```sh
./Scripts/testing/run_tests.sh
```

The app-hosted tests build without a development team: a project that names none is signed ad-hoc for the test run. A project that names a team keeps its own signing settings.

Agent Monitor also has an end-to-end slice: the real app and the real `claude` CLI, the model replaced by a local mock, one question answered on the simulated device. It runs on demand, by harness (`--harnesses claude-cli,...`), and prints its plan first. It needs the packaged app as a Debug build with the firmware rendering library; the driver says what else is missing before it starts.

```sh
SIGNING_IDENTITY=- ./Scripts/build/build_app.sh --local-signing --firmware-screen
python3 ./Scripts/testing/e2e/run_e2e.py
```

macOS ties microphone and accessibility permissions to the app's signature. If you change how the app is signed, macOS will ask for those permissions again. Always launch the built `.app` bundle, not the bare executable.

### Simulated device

The simulated device stands in for a SlashVibe on your Mac, so you can try the device screen and plugins without hardware. Turn it on under *Settings › Developer* and open it from *Window › Show Simulated Device*.

Its screen needs the firmware rendering library from [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen), which the normal build does not include. If the window shows "Preview unavailable", build with `./Scripts/build/build_app.sh --firmware-screen` to download it.

The app loads the library from the bundle, or from the path named by the `SLASHVIBE_FIRMWARE_SCREEN_LIBRARY` environment variable. The test runners use that variable to hand the app-hosted tests a library built by `./Scripts/firmware-screen/build_firmware_screen.sh`.

## Repository layout

| Path | Contents |
|---|---|
| `Sources/` | App source code (Swift) |
| `Tests/` | Unit and integration tests, including shared protocol test vectors under `Tests/Fixtures/DeviceProtocols/` |
| `lab/agent-monitoring/fixtures/` | Recorded agent sessions (Claude Code, Codex, OpenCode) replayed by the agent monitoring tests |
| `sdk/` | Plugin SDK: Swift and Node libraries, message schemas and plugin templates |
| `Examples/speech-plugins/` | Example speech recognition plugins |
| `Config/` | Build settings, entitlements and backend environments |
| `docs/modules/Device/` | Device link, runtime IPC, wire protocols, settings and firmware update |
| `docs/modules/Plugins/` | Unified plugin host, PluginLink protocol and plugin package format |
| `docs/` | Architecture decisions and module documentation |
| `Scripts/` | Build, test and development scripts |
| `.github/` | Issue and pull request templates, workflows |

## Firmware

The source code of the screen firmware is in the [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen) repository. Firmware updates for the controller and the receiver are prebuilt and delivered through in-app remote distribution after sign-in.

## Contributing

We welcome issues and pull requests. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first: validate your changes, sign off your commits, and open a pull request targeting `main` using the repository template.

Questions and ideas are welcome on our [Discord](https://discord.com/invite/VXBQ4wPphY).

Found a security issue? Please don't open a public issue — follow [SECURITY.md](SECURITY.md).

## License

The SlashVibe App is governed by the standard GNU Affero General Public License v3.0 (AGPL-3.0), available in [LICENSE](LICENSE).

Use of the SlashVibe App for commercial purposes is permitted, subject to full compliance with the terms and conditions of the AGPL-3.0 license.

Should you require a commercial license that provides an exemption from the AGPL-3.0 requirements, please contact us at hello@slashvibe.ai.

Third-party components and their licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

### Trademarks

SlashVibe and the SlashVibe logo are trademarks and are not licensed under the AGPL-3.0. You may say that your project works with or is based on SlashVibe. Please don't use the name or logo as the name of your own product, or in a way that suggests your build is official or endorsed by us.

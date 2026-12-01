# SlashVibe plugin SDK

A SlashVibe plugin is a small program that the SlashVibe app runs on the user's
Mac. It can take over the device's screen, keys, joystick, microphone and
speaker, and it can add a page inside the app.

This directory has everything that is written for plugin authors: the protocol
reference, two client libraries, templates to start from, and the instructions
a coding agent needs to do the work.

## Two kinds of plugin

| Kind | What it is | Where |
|---|---|---|
| `device` | The default. A long-running program that takes over the device's screen, keys, joystick, microphone and speaker, and can add a page inside the app. | This page and all of `docs/`, except one |
| `speech-recognition` | An adapter that receives the audio of one dictation on standard input and returns the recognized text on standard output. The app starts it once per dictation. | [speech-recognition.md](docs/speech-recognition.md) |

Both are installed the same way, from a folder with a `manifest.json`. Its
`kind` field says which one a plugin is ([manifest.md](docs/manifest.md),
section 2.3).

## Three ways to write a `device` plugin

All three end in a plugin that the app runs the same way. Pick by what you know
and how much control you want.

| Way | Start from | Choose it when |
|---|---|---|
| **JavaScript or TypeScript, with the library** | The `node-widget` template: [quick-start.md](docs/quick-start.md) | You want a working plugin in minutes. The library does the handshake, the heartbeat, reconnects and retries. |
| **Swift, with the library** | The `swift-pixel` template: [quick-start.md](docs/quick-start.md) | You draw every frame yourself, or Swift is what you know. |
| **Any language, by hand** | [protocol.md](docs/protocol.md), then [implementing.md](docs/implementing.md) | Your language is neither, or you want to own every line. The protocol is one WebSocket and 26 messages. |

You do not need this repository to use the SDK: the templates work anywhere,
and the protocol reference is complete on its own.

**Working with a coding agent?** Read [AGENTS.md](AGENTS.md). It says which
path to take, holds the rules for implementing the protocol by hand, and lists
what to check before calling a plugin done. The templates ship with their own
`AGENTS.md`.

## What is here

```
sdk/
├── README.md          this page
├── AGENTS.md          instructions for coding agents
├── docs/              the documentation, in English
│   ├── quick-start.md       from an empty directory to a running plugin
│   ├── protocol.md          PluginLink v1: every message, when it is valid, what happens otherwise
│   ├── process.md           how the app launches, feeds and stops your process
│   ├── manifest.md          the package and manifest.json, settings, runtimes
│   ├── speech-recognition.md  a speech recognition adapter: one process per dictation, JSON Lines on stdin and stdout
│   ├── display.md           the screen: component trees, pixel frames, keys, microphone, speaker
│   ├── page.md              a web page inside the app
│   ├── node.md              the Node library
│   ├── swift.md             the Swift library
│   ├── implementing.md      writing a client by hand, with a checklist
│   └── troubleshooting.md   status labels, symptoms, the host log
├── schemas/           machine-readable contracts, JSON Schema 2020-12
│   ├── protocol.schema.json  every text message; rejects unknown fields
│   ├── view.schema.json      the component tree
│   └── manifest.schema.json  the manifest
├── node/              the Node library (TypeScript, compiled to CommonJS)
│   ├── src/                 the source
│   ├── dist/                the built library: what plugins use
│   └── test/                behavior tests, and tests that keep the docs true
├── swift/             the Swift library: one file, no dependencies
│   ├── PluginLinkClient.swift
│   └── tests/               the driver the test suites run
└── templates/
    ├── node-widget/         a counter with a device screen and a page
    └── swift-pixel/         a moving pattern, drawn pixel by pixel
```

## The libraries

| | Node | Swift |
|---|---|---|
| What you copy | `node/dist` and `package.json` into `node_modules/slashvibe` | `PluginLinkClient.swift` |
| Runtime | Node.js 22.4 or later | macOS; the toolchain is needed only to build |
| Dependencies | None | None |
| Entry | `require('slashvibe').run(extension)` | `SlashVibe.run(plugin)` |

They have the same API under the same names and follow the same rules. One
suite of behavior tests runs against both.

In the repository, `Scripts/dev/plugin_sdk.sh` puts a library into a plugin
directory (`vendor`, `vendor-swift`) and mirrors a directory into the app's
plugins folder (`sync`).

## Check that the SDK works

For everyone:

```sh
cd sdk/node
npm install          # once: the three development dependencies
npm test             # builds the Node library, runs its behavior tests, and checks every example in the docs
npm run test:swift   # the same behavior tests against the Swift library; needs the Swift toolchain
```

Inside the repository, against the app's real code: the connection server, the
process host, the manifest reader and the frame validator.

```sh
./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKDocsTests
```

The first runs both libraries, both templates (and any plugins under `plugins/`
if present) as real processes. It also checks a plugin of your own:

```sh
TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE=/path/to/your/plugin \
  ./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
```

Separate several directories with `:`. The `TEST_RUNNER_` prefix is what makes
`xcodebuild` hand the variable to the test process.

## Rules of this directory

- **English.** Everything under `sdk/` is written in English, for authors
  anywhere. The authoritative host specifications live in
  `docs/modules/Plugins/`. Where the two
  disagree, `docs/` is right: fix this directory.
- **Docs are tested.** Examples in the docs carry a tag, and tests decode them
  with the app's real code. A doc that drifts from the app fails a test.
- **Built output is committed.** `sdk/node/dist` is in the repository so that a
  plugin and the test suites need no build step. Change `src`, run
  `npm run build`, commit both.
- **No runtime dependencies** in either library. Plugins copy them in; a
  dependency would have to be copied too.
- **Smallest version that works.** Nothing here is added before a plugin needs
  it.

## Changing the protocol

A change to what goes on the wire touches the app first. The order, and the
rest of the rules for working on the SDK, are in [AGENTS.md](AGENTS.md#part-3-changing-the-sdk).

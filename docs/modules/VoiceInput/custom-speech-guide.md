# Connect your own speech recognition service

SlashVibe bundles no third-party recognition service. Recognition is handed to a **speech recognition plugin**: a plugin folder containing a `manifest.json` and a small program (called an "adapter"). The adapter hands the audio SlashVibe records to any recognition service — a cloud service such as OpenAI, Groq or Deepgram, or a model running directly on this machine. SlashVibe handles recording and writes the recognition result where you are typing.

Entry points:

1. **Plugins › Import Plugin**: install a recognition plugin. Recognition plugins carry a "Speech recognition" tag in the list.
2. **Settings › Voice › Recognition service**: select it in the dropdown, and its config items (API Key, model, etc.) appear below. These config items are the same copy as those seen in Plugins, and you can change them in either place.

The dropdown also has "SlashVibe Cloud", which is built in and not a plugin, available after signing in (the same for the open-source build you build yourself); when not signed in it is marked "(sign-in required)", and pressing the dictation key prompts you to sign in or connect a recognition plugin.

> Polish and scene awareness are SlashVibe Cloud features. When a recognition plugin is selected, the App currently skips the polish step, so these two items are unavailable for now; this is not a limitation of recognition plugins themselves. Screen context can still be used: once enabled, the text on screen is handed to the adapter, which can decide whether to use it.

## Fastest start: use the ready-made examples

The repo's `Examples/speech-plugins/` has two example plugins, using only the Python 3.9 standard library and needing no `pip`.

| Example folder | Used to connect | Config to fill in |
|------------|--------|------------|
| `openai-compatible` | OpenAI or other services compatible with `/v1/audio/transcriptions` (Groq, whisper.cpp server, etc.) | API Key (may be left empty for a local service); model name, default `whisper-1`; API address, default `https://api.openai.com/v1` |
| `whisper-cpp` | Local whisper.cpp, fully offline | Path of the ggml model file (default `~/whisper.cpp/models/ggml-large-v3-turbo.bin`); path of whisper-cli (default `~/whisper.cpp/build/bin/whisper-cli`) |

Steps:

1. **Plugins › Import Plugin**, and select the example folder (for example `Examples/speech-plugins/openai-compatible`). SlashVibe copies it into the plugin directory and leaves the original folder untouched.
2. Select it under **Settings › Voice › Recognition service**, and fill in the config per the table above.
3. Say a sentence to try it. If an error occurs, first see "What you see on errors" below; the adapter's errors are written to this plugin's "Output" tab in Plugins.

> **Where Python comes from**: the example manifest declares `"engine": {"type": "python", "version": "3.9"}`, and SlashVibe looks for Python on your Mac (first the login shell's `PATH`, then common install locations), so a Homebrew-installed Python also works. If there is only the system `/usr/bin/python3`, install the Xcode command line tools first (`xcode-select --install`). When no suitable Python is found, Plugins shows "Can’t start" with the reason.

## Write your own

Writing an adapter is plugin development, so it is documented with the plugin SDK: [speech-recognition.md](../../../sdk/docs/speech-recognition.md) under `sdk/docs/` (the folder and the manifest, the three reserved config keys, one dictation as one process, the messages, the timeouts, and a minimal adapter). The complete contract is the [Speech recognition adapter protocol v1](../Plugins/speech-adapter-protocol-v1.md).

After writing one, select its folder with "Import plugin" to install; after changing code, import again, and the same id is replaced directly with config kept.

## What you see on errors

| Message | Common cause | What to do |
|------|----------|--------|
| The selected recognition plugin is disabled | The selected plugin was turned off or uninstalled in Plugins. SlashVibe does not switch to another recognition service automatically | Re-enable it in Plugins, or pick another recognition service in Settings |
| Recognition service isn't set up yet | The adapter reported `not-configured`, for example the Key is not filled in or the route is wrong | Go back to Settings and complete it; check the `message` in the plugin log |
| Couldn't read the recognition plugin's settings | The plugin's config file is corrupted or its permissions were changed | Fill in the config again in Settings or Plugins (the config file is rewritten) |
| Can't run the recognition plugin | No suitable Python / Node is found, or the entry file does not exist or lacks execute permission | See the reason in Plugins |
| Your recognition service rejected the API key | The Key is wrong, expired or lacks permission | Check in the provider's console |
| Can't reach your recognition service | The adapter did not reply `ready` within 10 seconds, or it reported it cannot reach the service | Check the service address; for a local service confirm it is running first |
| Network unavailable | This machine is offline | After reconnecting, you can retry in Records |
| Recognition service quota used up or rate limited | The account balance is insufficient, or requests are too frequent | Check in the provider's console |
| Recognition plugin failed | The adapter crashed, exited without replying `done`, output was not JSON, or timed out | See this plugin's log in Plugins (the tail of what the adapter wrote to standard error is recorded there) |

As long as sound was recorded, the recording is saved when recognition fails. After fixing the config, you can retry in Records.

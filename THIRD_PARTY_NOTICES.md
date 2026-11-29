# Third-Party Notices

SlashVibe App includes or depends on the third-party components below. Each component is licensed under its own terms, which are reproduced in the listed files or available at the listed locations.

## Swift packages

| Component | Version | License | Source |
|---|---|---|---|
| swift-syntax | 602.0.0 | Apache-2.0 | https://github.com/swiftlang/swift-syntax |
| swift-testing | 6.2.4 | Apache-2.0 | https://github.com/apple/swift-testing |
| Zstandard (zstd) | 1.5.7 | BSD-3-Clause | https://github.com/facebook/zstd |

The zstd license text is included at `Sources/SlashVibeApp/Resources/ThirdPartyNotices/zstd-LICENSE.txt`.

swift-syntax and swift-testing are used at build and test time only and are not linked into the App.

## Fonts

| Font | License | License text |
|---|---|---|
| Geist | SIL Open Font License 1.1 | `Sources/SlashVibeApp/Resources/Fonts/Geist-OFL.txt` |
| Space Grotesk | SIL Open Font License 1.1 | `Sources/SlashVibeApp/Resources/Fonts/SpaceGrotesk-OFL.txt` |
| Noto Sans SC | SIL Open Font License 1.1 | `Sources/SlashVibeApp/Resources/Fonts/NotoSansSC-OFL.txt` |

## Third-party product icons

The App shows the icons of some third-party products (Google Chrome, Gmail and other Google Workspace apps, Gemini, ChatGPT, Slack) to identify where text was dictated or which app a session belongs to. These icons are trademarks of their respective owners, are not covered by this repository's license, and are used only to refer to those products.

## Device firmware

The App can update the firmware on a SlashVibe device. The source code of the screen firmware is in the [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen) repository, which has its own third-party notices.

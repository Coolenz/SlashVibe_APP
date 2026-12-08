# SlashVibe Contributor Guide

Welcome! SlashVibe is built in the open, and contributors of every level are welcome. This guide covers the SlashVibe App. The screen firmware has its own repository and guide: [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen).

If you work with a coding agent, start it on [AGENTS.md](AGENTS.md).

## How to Contribute

- **Contribute code** — add features or improve existing code. Follow the conventions of the code around your change and make sure all tests pass.
- **Fix bugs** — confirm the fix works and include a test for it.
- **Maintain issues** — help label, reproduce and sort out open issues.
- **Write documentation** — improve the guides, the protocol specs and the developer docs.
- **Build plugins** — plugins don't need changes to the App or firmware. The plugin interface is a preview; the protocol and package format are documented in the App repository under `docs/modules/Plugins/`, and the SDK, guide and templates are under [`sdk/`](sdk/README.md).
- **Help the community** — answer questions and share what you've built.

## Before You Start

Please read the [Code of Conduct](CODE_OF_CONDUCT.md) and the [LICENSE](LICENSE).

Security issues: please don't open a public issue. Follow [SECURITY.md](SECURITY.md).

## Setting Up Your Development Environment

- **App** — see "Build from source" in the App README.
- **Firmware** — see the [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen) README.

## Getting Started

New here? Start with issues labeled `good first issue`, `help wanted` or `bug`.

For anything larger than a small fix, open an issue first so we can agree on the approach. This matters most for:

- changes to the device protocol (HostLink, MC) or the plugin protocol (PluginLink) — the App, the firmware and existing plugins are all affected;
- new permissions for plugins;
- anything that changes how user data or audio is handled.

### Testing

Features without tests are considered non-existent. Add or update tests for the behavior you change, and make sure the existing tests pass. All tests can be run locally:

- **App** — `./Scripts/testing/run_tests.sh` (the app-hosted tests build without a development team: a project that names none is signed ad-hoc for the test run)
- **Firmware** — see the SlashVibe_Screen repository.

Say in your pull request whether you tested on a real SlashVibe device, and on which firmware version.

### Consider Opening Your Pull Request as a Draft

If your work isn't finished, or you want to discuss an approach, open the pull request as a draft. Mark it ready for review when it is.

### Contributor Compliance with Project Terms

We require every contributor to certify that they have the right to legally contribute to our project. Contributors express this by consciously signing their commits, thereby indicating their compliance with the [LICENSE](LICENSE).

A signed commit is one where the commit message includes the following content:

```
Signed-off-by: Your Name <your.email@example.com>
```

You can generate a signed commit using:

```sh
git commit --signoff -m "Your commit message"
```

### Commit Messages

- Start the subject with a Conventional Commits type and an optional scope: `feat`, `fix`, `docs`, `chore`, `refactor`, `test`, `perf` — for example `fix(agent-monitor): restore terminal jump`.
- One commit does one thing, and its subject says what that is.
- **The subject fits the one-line log, because that is where it is read.** `git log --oneline`, a review and a bisect show it alone: 72 characters including the type and scope, saying what changed.
- **The body says why the change exists and what happens because of it; the diff already shows how.**
- Sign off every commit, as described above.

### Getting Code Reviewed/Merged

1. Fork the repository and create a branch from `main`.
2. Keep each pull request focused on one change.
3. Use a Conventional Commits title for the pull request — it becomes the squash commit subject on `main`.
4. Fill in the pull request template: what changed, why, and how you verified it. Include screenshots or a short recording for UI changes.

A maintainer reviews every pull request and decides whether it is merged. Maintainers squash-merge so `main` keeps a linear history, and preserve your `Signed-off-by` trailer in the squash commit. Please run the tests locally before you open it. Maintainers aim to review within a reasonable time; if yours is stuck, leave a comment on the pull request or the related issue.

### Other Suggestions

Talk to us before you start on a large change — open an issue or ask on [Discord](https://discord.com/invite/VXBQ4wPphY).

## Important Contribution Guidelines

### Branch Strategy

`main` is the default branch for active development — submit features, refactors, optimizations and fixes here.

## Contact Us

- GitHub Issues in the repository you are contributing to
- [Discord](https://discord.com/invite/VXBQ4wPphY)

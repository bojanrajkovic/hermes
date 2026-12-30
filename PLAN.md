# Hermes documentation index

Hermes is a Mac app, and an iPhone and iPad app, for reviewing GitHub pull
requests. Both build from one Swift package. This file lists the
documentation. Read it with [PROGRESS.md](PROGRESS.md) to get up to speed.

## Start here

- [README.md](README.md): what Hermes does, requirements, build commands, and keyboard shortcuts.
- [PROGRESS.md](PROGRESS.md): what works, and what is known not to work or is unverified.
- [PROBLEMS.md](PROBLEMS.md): build and dependency problems and how the repository handles each.

## How it works

- [plans/architecture.md](plans/architecture.md): the targets, what each owns, how state and data flow, and each window's back and forward history.
- [plans/store.md](plans/store.md): `GitHubStore`, the one copy of everything Hermes knows about GitHub, which answer wins when two fetches disagree, how polling follows what's on screen, the cache that shows the lists at launch, and how the ignore list syncs through iCloud.
- [plans/github.md](plans/github.md): authentication through `gh`, the API client, how the lists load, and how the apps load images attached on github.com.
- [plans/diff-viewer.md](plans/diff-viewer.md): loading, rendering, and refreshing a diff; review comments; go to definition.
- [plans/deep-links.md](plans/deep-links.md): the `hermes://` links and what each opens.
- [plans/sessions.md](plans/sessions.md): launching Claude Code sessions, worktrees, and the embedded terminal.
- [plans/design-system.md](plans/design-system.md): the type scale, layout metrics, and shared views in `HermesUI`.
- [plans/build-system.md](plans/build-system.md): how `make` and `build.sh` turn the package into a signed app, the tool versions `mise.toml` and `.xcode-version` pin, which dependency updates Renovate opens and merges, and the test switches.
- [plans/ios.md](plans/ios.md): which targets build for iOS, how Mac-only code stays out of that build, how the iPhone and iPad app is built, signed, and uploaded to TestFlight, how sign-in and token refresh work, how the tabs, the lists, Search, the pull request page, the issue page, the stack page, the file list, and the diff work, how the user comments, submits a review, and merges, how Go to Definition searches a downloaded archive of the repository, and how the app and its share extension open links.
- [plans/notifications.md](plans/notifications.md): how the iPhone and iPad app registers for notifications with a relay, how the notification extension writes a notification's text, how the app finds new pull request states in the background, and how the Mac app posts its own notifications.
- [plans/relay.md](plans/relay.md): the relay Worker in `relay/`, the requests it answers, which notifications it sends to phones, its packages, lint rules, and layout, and how to check a change to it.

## Decisions

- [plans/webhooks.md](plans/webhooks.md): the optional webhook forwarders that make a change show in seconds, and which repositories get one.
- [plans/relay-privacy.md](plans/relay-privacy.md): what the relay handles, who can see each piece, how to check what is running, and where the protection stops.
- [plans/relay-client.md](plans/relay-client.md): how Hermes sets up, publishes, finds, and joins a relay tenant, keeps its connection, and reloads what an event names.
- [plans/attention-inbox.md](plans/attention-inbox.md): what puts a pull request in "Needs Your Attention", and how the reasons rank.

## Rules

- [CLAUDE.md](CLAUDE.md) and [AGENTS.md](AGENTS.md): instructions for agents working in this repository. AGENTS.md is a symlink to CLAUDE.md.
- [SWIFTUI-RULES.md](SWIFTUI-RULES.md): general SwiftUI rules with the failure each one prevents. Code comments cite its section numbers.

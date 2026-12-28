# Hermes

Hermes is a macOS app for reviewing GitHub pull requests. It lists the open
pull requests and issues of an account, shows diffs with batched review
comments, shows CI checks and their logs, and starts Claude Code sessions from
a pull request or an issue.

![A pull request's diff](plans/screenshots/split-threads.jpg)

An iPhone and iPad app builds from the same package. It signs in to GitHub and
doesn't show pull requests yet. [plans/ios.md](plans/ios.md) describes it.

## Requirements

- macOS 26 or newer.
- The Xcode that `.xcode-version` names. It provides `swift`, `codesign`, and
  `iconutil`. With [xcodes](https://github.com/XcodesOrg/xcodes), `xcodes install`
  installs it.
  The Mac app's build does not use an Xcode project or `xcodebuild`.
- The GitHub CLI, logged in: `brew install gh`, then `gh auth login`. Hermes
  reads its token from `gh auth token` and stores no credentials.
- `git`.
- The `claude` CLI, only for starting Claude Code sessions.
- [mise](https://mise.jdx.dev), only for working on the relay in `relay/` or
  building the iPhone and iPad app. `mise.toml` pins Node, pnpm, and XcodeGen.

Hermes works with github.com. It is not sandboxed, because it runs `gh`,
`git`, and `claude` and reads your local checkouts.

## Install

Each [release](https://github.com/bojanrajkovic/hermes/releases) has a signed,
notarized `Hermes-X.Y.Z-macos-arm64.zip`. Unzip it and move `Hermes.app` to
`/Applications`.

With [mise](https://mise.jdx.dev):

```sh
mise use -g 'github:bojanrajkovic/hermes[bin_path=Hermes.app/Contents/MacOS]'
open "$(mise where github:bojanrajkovic/hermes)/Hermes.app"
```

`bin_path` keeps `Hermes.app` whole. Without it, mise unpacks only the
bundle's contents, and macOS can't route Hermes links to the app. mise checks
the release's build attestation before it installs.

## Build and run

```sh
make build   # compile and assemble build/Hermes.app, signed ad hoc
make run     # optimized build, then open the app
make test    # run the test suite
make check   # compile only
make help    # every target
```

The first build fetches and compiles the tree-sitter grammars and libghostty,
so it takes a few minutes. See [plans/build-system.md](plans/build-system.md).

## Features

**Lists**

- Open pull requests and issues for your personal account or any organization
  you belong to.
- Inbox navigation: filters across repositories (Needs Your Attention, Yours,
  Failing CI, Drafts, Bots, and All Pull Requests) above the list of
  repositories.
- Stacked pull requests are grouped, and you can move up and down a stack.
- Merge a pull request when GitHub says it can merge, with the repository's
  default method or another it allows. A stacked pull request merges with the
  ones below it, through the `gh stack` extension.
- Bot pull requests are hidden unless their checks fail or they have merge
  conflicts.
- A command palette jumps to a repository, a pull request, or an issue. It
  also opens `repo#123` for items that are not in the lists.

**Live updates**

- With "Get changes as they happen" on, a change shows in about two seconds.
  The GitHub CLI's webhook forwarder delivers changes for your own
  repositories and for organizations that you own and picked in Settings.
- A relay delivers live changes for an account's other repositories. An account's
  owner sets one up from Settings, which creates a GitHub App that belongs to
  the account, and members connect from Hermes. The relay passes GitHub's
  events on and stores nothing from them. Its code is in `relay/`, and you can
  run your own. See [plans/relay-client.md](plans/relay-client.md),
  [plans/relay.md](plans/relay.md), and, for what the relay's operator can
  see, [plans/relay-privacy.md](plans/relay-privacy.md).

**Diffs**

- Every changed file in one scrolling list, with a file tree beside it.
- Unified and side-by-side layouts, syntax highlighting, and intraline changes.
- Expanders reveal the unchanged lines around a hunk.
- ⌘F finds text in the diff's lines, including files collapsed as viewed.
- Click an identifier to see its definition in a pane under the diff, or
  ⌘-click it to list the lines in the repository that use it.
- Markdown files can show a rendered diff, including Mermaid diagrams.
- An open pull request reloads in place when its head commit changes.

**Reviews**

- Comment on a line or a range of lines, and reply to existing threads.
- Comments are drafts on your Mac until you finish the review. Hermes sends
  them as one review with a verdict: Comment, Approve, or Request Changes.
- Drafts whose lines left the diff are kept as outdated comments, and you can
  move them to a new line.

**Checks**

- A commit's checks grouped by workflow, refreshed while any is running.
- A log viewer for GitHub Actions jobs with collapsible groups, ANSI colors,
  and search. A failing log opens at its first error.

**Claude Code sessions**

- Start `claude` from a pull request or an issue in an embedded terminal.
- A local session runs in a git worktree of your checkout. Hermes never
  changes your main working copy.
- The session screen shows the terminal beside a live diff of the worktree.

## Keyboard shortcuts

| Shortcut | Action |
|----------|--------|
| ⌘K | Command palette |
| ⌘N | Start a Claude session from the open pull request or issue |
| ⇧⌘N | New window |
| ⌥⌘O | Open a link in a new window |
| ⌘R | Refresh the lists, or the checks in the Checks tab |
| ⇧⌘B | Show or hide all bot pull requests |
| ⇧⌘O | Open the current item on GitHub |
| ⌘1, ⌘2, ⌘3, ⌘4 | Conversation, Files, Checks, or Sessions tab of a pull request |
| ⌘[ and ⌘] | Go back and forward through what the window showed |
| ⌥⌘[ and ⌥⌘] | Down and up the stack |
| ⌃⌘↓ and ⌃⌘↑ | Next and previous file in the diff |
| ⌃⌘V | Mark the current file as viewed or unviewed |
| ⌃⌘L | Switch between the unified and side-by-side layouts |
| ⌘+, ⌘-, ⌘0 | Bigger, smaller, or default code size |
| ⌘↩ | Add the comment being written to the review, submit the review, or send a conversation comment |
| ⌘F | Search the open diff or log |
| ⌘G and ⇧⌘G | Next and previous search match in the diff or log |
| ⌥⌘D | Show or hide a session's diff |
| ⌘, | Settings |

## Screenshots

Inbox navigation, with filters across repositories:

![Inbox navigation](plans/screenshots/nav-inbox.jpg)

The side-by-side layout with review threads:

![Side-by-side diff with review threads](plans/screenshots/split-threads.jpg)

A rendered Markdown diff:

![Rendered Markdown diff](plans/screenshots/rendered-markdown.jpg)

A CI log:

![CI log viewer](plans/screenshots/ci-log.jpg)

A Claude Code session:

![Session terminal](plans/screenshots/session-terminal.jpg)

The command palette:

![Command palette](plans/screenshots/palette.jpg)

## Documentation

[PLAN.md](PLAN.md) is the index. [PROGRESS.md](PROGRESS.md) says what works
and what does not.

## License

MIT. See [LICENSE](LICENSE).

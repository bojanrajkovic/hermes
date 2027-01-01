# Architecture

Hermes is a macOS app for reviewing GitHub pull requests. It lists open PRs and
issues for an account, shows diffs with batched review comments, shows CI
status and logs, and starts Claude Code sessions from a PR or an issue.

## Targets

Logic lives in `*Kit` library targets with no UI, so it is testable without a
window. Each feature's views live in a `*UI` target. The `Hermes` executable
wires them together.

```mermaid
graph TD
    Hermes --> DiffUI
    Hermes --> ChecksUI
    Hermes --> SessionsUI
    Hermes --> MarkdownUI
    DiffUI --> DiffKit
    DiffUI --> SyntaxKit
    DiffUI --> RepoKit
    DiffUI --> GitHubKit
    DiffUI --> MarkdownUI
    ChecksUI --> GitHubKit
    ChecksUI --> MarkdownUI
    SessionsUI --> RepoKit
    SessionsUI --> GitHubKit
    SyntaxKit --> TreeSitterScanners
    DiffUI --> HermesUI
    ChecksUI --> HermesUI
    SessionsUI --> HermesUI
    Hermes --> HermesUI
    Hermes --> StateKit
    HermesUI --> StateKit
    DiffUI --> StateKit
    ChecksUI --> StateKit
    StateKit --> GitHubKit
```

The `Hermes` and `HermesUI` targets also import `GitHubKit` directly, and
`Hermes` imports `RepoKit`. Those edges are left out of the diagram.

| Target       | Owns |
|--------------|------|
| `GitHubKit`  | Token from `gh auth token`, REST and GraphQL calls, domain models, the bot filter. Device sign-in and its Keychain token store, which the iOS app uses. What a relay's notification contains, and the code that writes its text. |
| `StateKit`   | `GitHubStore`: the one copy of every pull request, issue, and repository Hermes has loaded, each account's lists, and the polling that keeps them fresh. See [store.md](store.md). The attention ranking, the Inbox filters, and the query matching for the command palette and the iOS Search tab are here too. `IgnoreList` syncs the ignored repositories between the Mac and iOS apps. `Relays` stores the relay tenants and manages their connections. `WebhookUpdates` applies each webhook delivery to the store. `StateChanges` finds the new states that both apps notify the user about, such as a pull request that became ready to merge. `NotificationChoices` saves the notification switches and the pull requests' last states. |
| `RepoKit`    | Running `git`. A cache of bare clones for reading files at a PR's head commit. Local checkouts, worktrees, working-tree diffs, and file change watching. For the iOS app, a cache of unpacked commit archives and a search of their files without `git`. |
| `DiffKit`    | Parsing unified diffs, pairing lines for split view, intraline changes, review comment positions. Pure. |
| `SyntaxKit`  | Tree-sitter: language detection, highlighting, finding definitions in a source file. Pure. |
| `TreeSitterScanners` | C sources of four grammar scanners that their packages do not compile as dependencies. See [PROBLEMS.md](../PROBLEMS.md). |
| `MarkdownUI` | GitHub-flavored Markdown in a `WKWebView`, including Mermaid, and a rendered ("rich") diff of two Markdown versions. Clicking an image opens it in a lightbox window. |
| `HermesUI`   | `Theme` (type scale and metrics), small shared views, the rows and header badges that both apps show (the pull request, issue, repository, and stack rows), the notification switches, and the `.showing` modifier that tells the store what a view shows. |
| `DiffUI`     | The diff viewer: file list, unified and split layouts, review comments, definition lookup. The target also has the iOS app's file list and unified diff. |
| `ChecksUI`   | CI check lists, the detail of one check, and the log viewer, for both apps. |
| `SessionsUI` | The embedded terminal and Claude Code session launching. |
| `Hermes`     | Window, navigation, account picker, PR and issue lists, command palette, settings, the Mac's notifications. |
| `AccountsUI` | The iOS app's sign-in screens and account menu, and the model of who is signed in. |
| `MobileShell` | The iOS app's window, tabs, lists, and Search. Its pages for a pull request, an issue, a stack, the changed files, and a diff. The code that decides what a link opens. The Relays sheet, and the sign-in and background handling that relays need on iOS. The Notifications sheet, and the handling of [notifications](notifications.md). `MobileShell` is where features meet on iOS. |

A `*UI` target never imports another feature's `*UI` target, except
`MarkdownUI` and `HermesUI`. The app target is the only place features meet.

The iPhone and iPad app links every target except `SessionsUI` and `Hermes`,
so all the others also compile for iOS. Code that runs `gh` or `git`, and
views built on AppKit, compile on macOS only. `AccountsUI` and `MobileShell`
exist for the iOS app, and the diagram above leaves them out. See
[ios.md](ios.md).

Each part has its own document: [github.md](github.md),
[diff-viewer.md](diff-viewer.md), [sessions.md](sessions.md), and
[design-system.md](design-system.md).

## State

Each feature owns an `@Observable @MainActor` model. Views receive models and
values as parameters or through `@Environment`. There is no `ObservableObject`.

`GitHubClient` is an `actor`. One instance is created at launch and passed to
the models that need it.

The `Hermes` target splits its state in three:

- `AppStore`, one for the app: the signed-in user, Claude sessions, settings,
  and the `GitHubStore`.
- `GitHubStore`, one for the app: every pull request, issue, and repository
  Hermes has loaded, and each account's lists as keys into them. Every window
  reads the same copy, so each list loads once. See [store.md](store.md).
- `WindowModel`, one per window: the account the window shows and what it
  shows of it, such as the selection, the scope, and the tab.

Each window is a `WindowGroup` window whose value is a `WindowState`: its
account, a `hermes://` link to what it shows, the pull request tab, and which
list groups are open, kept current as the window changes. macOS saves it with
the window, so when the system setting "Close windows when quitting an
application" is off, a relaunch brings each window back as it was. Per-window
state goes in `WindowState` rather than `@SceneStorage`, so there is one place
to look for it. A field added later decodes to its default from a window saved
before it existed. New windows come from File ▸ New Window (⇧⌘N),
File ▸ Open Link in New Window… (⌥⌘O), ⌥↩ in the command palette, Open in New
Window on list rows, and links that end in `?window=new`.

```mermaid
graph LR
    S[AppStore] --> G[GitHubStore]
    W1["WindowModel (you)"] --> G
    W2["WindowModel (you)"] --> G
    W3["WindowModel (org)"] --> G
```

### Back and forward

Each window keeps its own history of places. Go ▸ Back (⌘[), Go ▸ Forward (⌘]), and the
chevron buttons at the leading edge of the list column move through it. A `Place` stores the
sidebar scope, the repository list, the open item, and the pull request tab.
`NavigationHistory` stores the places.

`WindowRoot` records the window's place in one `onChange` that runs whenever the place
changes. Every way of moving changes the place, so that `onChange` records all of them: the
sidebar, a list, ⌘K, a `hermes://` link, a link between items, and the stack switcher.
SwiftUI calls `onChange` once per view update, so `navigate(to:)`, which sets the destination
and then the scope, makes one entry.

A place with the current place's scope and item replaces the current place. Switching tabs
or lists updates the current entry, so going back reopens an item on the tab you left it on.
Any other place becomes current, and the history clears the forward places, as a browser
does. The history keeps at most 100 places behind the current one.

```mermaid
graph LR
    A["Needs Your Attention"] -->|"pick #12"| B["#12, Files"]
    B -->|"⌘3"| B2["#12, Checks (replaces)"]
    B2 -->|"sidebar: airway"| C["airway, #12, Checks"]
    C -.->|"⌘["| B2
```

Back and forward skip and drop places that the window can no longer show, such as a
repository that left the sidebar or a session that ended. They always keep a pull request or
issue, because the detail pane can load an item that left the lists. Switching accounts clears the history, because
the old account's places aren't in the new account's lists.

## Data flow

```mermaid
sequenceDiagram
    participant UI as Views
    participant M as Feature model
    participant GH as GitHubClient
    participant Git as RepoKit
    UI->>M: select PR
    M->>GH: diff, review threads, checks
    GH-->>M: values
    M->>Git: fetch head commit (background)
    UI->>M: click symbol
    M->>M: SyntaxKit looks for a local in the clicked file
    M->>Git: if it isn't a local, grep symbol at head commit
    M->>M: SyntaxKit finds definitions in candidates
    M-->>UI: definition location
```

## Refresh

- The PR and issue lists refresh every 15 seconds while Hermes is the active
  app, and on the interval set in Settings (60 seconds by default) while it is
  in the background. They also refresh when the app becomes active, if the last
  refresh is more than 10 seconds old. The store polls each account a window
  shows, so two windows on an account cost one refresh. See [store.md](store.md).
- An account's first load fetches the viewer's own PRs and review requests,
  shows them, then fetches the rest. Later refreshes search for the PRs updated
  since the last one, because reloading every PR of an organization with
  hundreds of repositories uses up GitHub's rate limits. They also load by ID
  the PRs on screen and every PR whose checks have not passed, since the search
  trails a change and a check that finishes does not change its PR's update
  time. [github.md](github.md) has the details.
  Repositories reload on ⌘R, once they are 10 minutes old, and when a relay
  sends a `repository` event or a changed repository list. A repository
  archived after the first load keeps its PRs until the app relaunches.
- An open PR polls its head commit every 10 seconds while any of its screens
  is up. When the head changes, the diff reloads in place and keeps the scroll
  position. When the update time changes, its conversation and threads reload.
- A commit's checks reload every 10 seconds while any check is queued or
  running, a workflow run waits for approval, or a required check is missing. The checks tab
  and the conversation's summary share one load.
- A webhook forwarder or a relay tenant reports a change within seconds.
  Hermes applies what its payload carries to the pull request's row, and to
  the conversation, review threads, and checks on screen, and loads from
  GitHub only what the payload lacks. See [webhooks.md](webhooks.md) and
  [relay-client.md](relay-client.md).
- A local diff of a session's worktree reloads when files under the worktree
  change. `RepoKit` watches with FSEvents and debounces. The diff of one
  branch of a local stack loads once.

## Review comments

Draft comments are stored on disk per PR until submitted, so quitting the app
does not lose them. Submitting sends every draft as one review. A comment is
never posted on its own.

## Claude Code sessions

A session is a `claude` process in an embedded terminal. It starts from a PR
or an issue, in a git worktree of the repository's local checkout. The launch
sheet picks the environment: this Mac, with or without Remote Control, or a
saved cloud environment ID. The same sheet shows the command line for copying.
A cloud session creates no worktree.

A session records the branch it works on. A PR whose head branch matches is
that session's PR, which links an issue to the PR a session opened for it.

## Process and sandbox

The app is not sandboxed. It runs `gh`, `git`, and `claude`, and reads
checkouts under the search folders set in Settings, `~/Projects` by default.
First-run setup, a sheet shown once after sign-in, confirms the account, asks
for these folders, and offers webhook forwarders, relay setup, and
notifications.

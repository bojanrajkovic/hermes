# iOS

Hermes for iPhone and iPad shares this package with the Mac app. The app signs
in to GitHub, lists the signed-in user's open pull requests, and shows a pull
request's overview: its state, description, timeline, checks, and stack. It
lists a pull request's changed files and shows each file's diff with its
review threads. From a diff, it shows the lines that the diff leaves out, the
whole file, and a Markdown file's rendered diff. The user can mark a file as
viewed, comment on lines, reply to threads, submit a review, comment on a pull
request or an issue, and merge. The app shows a check's log, steps, or summary,
and runs failed jobs again. It also lists a repository's issues,
shows an issue, and searches both GitHub and the loaded pull requests and issues.
It opens `hermes://` links, and its share extension opens github.com links. A relay
can send it [notifications](notifications.md).

## What builds for iOS

`Package.swift` declares macOS 26 and iOS 27.1. Its `HermesShared` library
product lists the targets that build for iOS, and the iOS app links that
product. `SessionsUI` and the `Hermes` executable build for macOS only, because
sessions, the terminal, and the Mac app's windows exist only on the Mac.

```mermaid
graph TD
    subgraph shared["HermesShared: macOS and iOS"]
        MobileShell --> AccountsUI
        MobileShell --> ChecksUI
        MobileShell --> DiffUI
        MobileShell --> MarkdownUI
        MobileShell --> HermesUI
        MobileShell --> StateKit
        MobileShell --> RepoKit
        AccountsUI --> HermesUI
        AccountsUI --> GitHubKit
        DiffUI --> DiffKit
        DiffUI --> SyntaxKit
        DiffUI --> RepoKit
        DiffUI --> MarkdownUI
        DiffUI --> HermesUI
        ChecksUI --> MarkdownUI
        ChecksUI --> HermesUI
        HermesUI --> StateKit
        StateKit --> GitHubKit
        SyntaxKit --> TreeSitterScanners
    end
    subgraph mac["macOS only"]
        Hermes --> SessionsUI
    end
    Hermes --> DiffUI
    Hermes --> ChecksUI
    SessionsUI --> HermesUI
```

A target that builds for iOS can still contain code that compiles only on
macOS:

| Target | What compiles on iOS |
|--------|----------------------|
| `DiffKit`, `SyntaxKit`, `TreeSitterScanners`, `StateKit` | Everything. |
| `GitHubKit` | Everything except the code that runs `gh`: reading the token and forwarding webhooks. |
| `RepoKit` | The `SourceTree` protocol, `ArchiveCache`, and the trees that read files without `git`: `DirectoryTree`, `MemoryTree`, and `RemoteCommitTree`. The rest runs `git`. |
| `HermesUI` | Everything except the code built on AppKit. |
| `MarkdownUI` | `MarkdownView`, `MarkdownDiffView`, the web view that hosts the bundled page, and the page itself. The image window is Mac-only, and the image sheet is iOS-only. |
| `DiffUI` | The models, the row layout, and the code that draws a line. The file list and the diff view in [Files and diff](#files-and-diff) build only for iOS. The Mac's views are Mac-only, and so are the working-tree and local-branch sources. |
| `ChecksUI` | The models, the log's parser, search, and renderer, and the views that draw a check, its steps, and its summary. Each app has its own check list, check header, and log view. The log view uses `NSTextView` on the Mac and `UITextView` on iOS. |
| `AccountsUI` | Everything. Its model also compiles on macOS, where the tests run. Its views are iOS-only. |
| `MobileShell` | Everything. On macOS only `LinkRoute` compiles, because it has tests. |

On iOS, shared code works differently in these places:

- **`GitHubClient` requests its token from the `TokenStore`.** The initializer
  without a `token` argument reads the token from `gh`, so it exists on macOS
  only. The iOS app uses `init(login:tokens:)`. See [Tokens](#tokens).
- **`MarkdownView` opens an image in a sheet and ignores links to anchors.**
  [Markdown](#markdown) describes the sheet. The Mac opens an image in an AppKit
  window instead. A tap on a link to an anchor in the same comment doesn't scroll to the
  anchor, because the screen scrolls the page and the web view doesn't.
- **`DiffModel` reads the diff from GitHub, and files through `headTree`.**
  `RepoCache` is an empty type on iOS, because an iOS app can't run `git`. So
  the model loads the diff from GitHub, and reads a file at the head commit
  from the tree that `ChangedFiles` gives it. See
  [File contents](#file-contents). When GitHub rejects a diff as too large,
  the app builds it from the pull request's file list. A pull request with
  3,000 files or more fails to load, and the error says that Hermes on a Mac
  can show it. See
  [A diff built from the file list](github.md#a-diff-built-from-the-file-list).
- **Go to Definition searches a downloaded archive.** The Mac searches a
  clone with `git grep`. The iOS app downloads the head commit as a zip
  archive and searches the unpacked files itself. See
  [Code navigation](#code-navigation).

## Keeping Mac code out of the iOS build

Mac-only code goes inside `#if os(macOS)`. That covers views built on AppKit,
and code that starts a process, because iOS can't run `gh` or `git`.

- A file that is Mac-only throughout starts with `#if os(macOS)` and ends
  with `#endif`.
- A file with both shared and Mac-only code wraps only its Mac-only
  declarations in `#if os(macOS)`.
- Shared code that needs a platform type uses a small type alias.
  `PlatformImage` in `HermesUI` is `NSImage` or `UIImage`. `HermesUI`
  also defines `PlatformColor` and `PlatformFont` for the code that draws a
  diff's lines and a check's log. Add an alias only when code on both platforms
  needs the type.

iOS-only code goes inside `#if os(iOS)` in the same two ways. The iOS app's
views are iOS-only, because they use UIKit's pasteboard and iOS toolbar
placements.

The tests run on macOS only, so a model that has tests compiles on both
platforms.

## The app

The iOS app has two parts. Almost all of it is package code:

- **`MobileShell`** is the package target where features meet on iOS, as the
  `Hermes` target is on the Mac. `RootView` is the app's window. It shows the
  signed-out screen or the signed-in app. `AppModel` holds the state that
  outlives a view: the `AccountsModel`, and a `UserModel` for the current
  user. It's the iOS counterpart of the Mac's `AppStore`.
- **`Mobile/`** contains the Xcode app target, `HermesMobile`. Keep other code
  out of `Mobile/App`, because `make ios-check` and the tests don't cover it. It
  has:
  - the asset catalog with the app icon
  - the privacy manifest
  - the `@main` type, which shows `RootView`
  - the app delegate, which passes iOS's calls about notifications to
    `MobileShell`

Each feature's views and model go in a `*UI` target, as on the Mac.
`AccountsUI` is the first one made for iOS. The tabs and lists are in
`MobileShell`, as the Mac's lists are in `Hermes`. See [Lists](#lists).

An iOS app needs an Xcode project.
[XcodeGen](https://github.com/yonaskolb/XcodeGen) writes
`Mobile/HermesMobile.xcodeproj` from `Mobile/project.yml`, and git ignores the
result. `project.yml` sets the bundle IDs, the Info.plist keys, and the team.
It declares three targets. The app links the `HermesShared` product of the
package in the parent directory and contains
[the share extension](#the-share-extension) and
[the notification extension](notifications.md#an-alert). Each extension links the
package's `HermesLinks` product. `mise.toml` pins XcodeGen.

The app has the same bundle ID as the Mac app, `com.coderinserepeat.hermes`. Two
targets have entitlements:

| Entitlement | App | Notification extension | What it's for |
|---|---|---|---|
| iCloud key-value store | Yes | No | Syncs [the ignore list](#ignored-repositories) with the Mac app |
| Push notifications | Yes | No | Lets the app get a device token |
| Keychain group `com.coderinserepeat.hermes.shared` | Yes | Yes | Stores [the sign-ins](#tokens) |
| App Group `group.com.coderinserepeat.hermes` | Yes | Yes | Contains the lock file for [a token refresh](#tokens) |

## Building for iOS

| Command | What it does |
|---------|--------------|
| `make ios-check` | Compiles the `HermesShared` targets for the iOS simulator. It needs only Xcode. |
| `make ios` | Builds the app for the simulator, at `build/ios/Build/Products/Debug-iphonesimulator/Hermes.app`. |
| `make ios-project` | Writes `Mobile/HermesMobile.xcodeproj`. Open it in Xcode to run the app on a simulator or a device. |
| `make ios-archive` | Builds a signed release archive at `build/Hermes.xcarchive`. |
| `make testflight` | Runs `make ios-archive`, then uploads the archive to App Store Connect. |

`swift build` can't build for iOS, so every command runs `xcodebuild`. Each
command writes to `build/ios`. Xcode's iOS platform must be installed. Every
command except `make ios-check` also needs mise, which runs XcodeGen.

`make ios-check` builds the `HermesShared` scheme, which Xcode generates from
the library product, so it works without an Xcode project. `make ios` compiles
the same targets and the app target. Run `make ios-check` after changing a
target that builds for iOS, and `make ios` after changing anything under
`Mobile/`.

Both simulator builds sign ad hoc, and the app needs that signature to use the
Keychain. A build fails on a resource bundle that `codesign` can't sign for
iOS. See [PROBLEMS.md](../PROBLEMS.md).

`make ios-project` copies `Package.resolved` into the generated project,
because Xcode reads package versions from inside the project. The iOS app then
uses the versions that the Mac app uses.

CI's `Compile and test` job runs `make ios` after the tests.

To run the app, boot a simulator and install the build:

```sh
make ios
xcrun simctl install booted build/ios/Build/Products/Debug-iphonesimulator/Hermes.app
xcrun simctl launch booted com.coderinserepeat.hermes
```

A debug build reads these environment variables, for taking screenshots
without tapping and for loading from GitHub without a sign-in. A release build
ignores them. `simctl launch` passes a variable to the app when its name
starts with `SIMCTL_CHILD_`.

| Variable | Effect |
|----------|--------|
| `HERMES_DEMO=1` | Signs in two invented users, kept in memory, and fills the lists with invented pull requests. The users' tokens aren't real, so the app doesn't load from GitHub. |
| `HERMES_TOKEN=<token>` | Signs in the user that the GitHub token belongs to and loads the lists from GitHub. The app keeps the sign-in in memory instead of the Keychain. |
| `HERMES_SHOW_IGNORED=1` | Shows the ignored repositories. The saved list doesn't change. A release build reads this variable too. |
| `HERMES_SCREEN=sign-in` | Starts a sign-in at launch, so the screen shows a code from GitHub. |
| `HERMES_SCREEN=repositories` | Starts on the Repositories tab. |
| `HERMES_SCREEN=pull-request` | Opens the first pull request in the Inbox. |
| `HERMES_SCREEN=timeline` | Opens the first pull request in the Inbox, scrolled to the end of its timeline. |
| `HERMES_SCREEN=checks` | Opens the checks of the first pull request in the Inbox. |
| `HERMES_SCREEN=check` | Opens the page of a failed job, with its log. |
| `HERMES_SCREEN=check-steps` | Opens the page of a running job, with its steps. |
| `HERMES_SCREEN=check-summary` | Opens the page of a check that has a summary. |
| `HERMES_SCREEN=files` | Opens the changed files of the first pull request in the Inbox. |
| `HERMES_SCREEN=diff` | Opens the same files, scrolled to the middle of one file, so the file's header is stuck to the top. |
| `HERMES_SCREEN=jump` | Opens the same files, with the sheet that lists them. |
| `HERMES_SCREEN=threads` | Opens the same files, scrolled to a review thread's card. |
| `HERMES_SCREEN=composer` | Opens the same files, with a reply to a review thread being written. |
| `HERMES_SCREEN=review` | Opens the first pull request in the Inbox, with the sheet that submits a review. |
| `HERMES_SCREEN=definition` | Opens the changed files with the definition sheet over them, showing the definition of an identifier. Invented files stand in for the repository's archive. |
| `HERMES_SCREEN=references` | The same, with the sheet listing the lines that use the identifier. |
| `HERMES_SCREEN=definition-partial` | The same, without the invented files, so the sheet shows a search of the changed files and the Search Whole Repository button. |
| `HERMES_SCREEN=downloading` | Opens the changed files with the progress bar of a repository download under the title. |
| `HERMES_SCREEN=unpacking` | Opens the changed files with the progress bar of an unpack under the title. |
| `HERMES_SCREEN=definition-downloading` | Opens the definition sheet over the changed files during a download, so the sheet's note shows the download's progress. |
| `HERMES_SCREEN=file` | Opens a whole file over its diff, at the file's first change. |
| `HERMES_SCREEN=rendered` | Opens a Markdown file's rendered diff. |
| `HERMES_COPIES=<n>` | Adds `n` copies of the demo's changed files to every pull request, each in its own directory. Use it to measure a pull request with hundreds of files. |
| `HERMES_FILE=<path>` | The file that the `diff`, `threads`, `composer`, `file`, `rendered`, and definition screens show. The default is the file that has the invented review threads. The `file` screen defaults to `Sources/StateKit/Polling.swift`, and the `rendered` screen to `plans/polling.md`. The demo has the whole text of both. |
| `HERMES_ARCHIVE=wait` | The app waits to download a repository's archive, as it does on cellular data, and reads each file from GitHub. Search Whole Repository still downloads the archive. |
| `HERMES_SCREEN=stack` | Opens the stack page of the first stacked pull request in the Inbox. |
| `HERMES_SCREEN=issues` | Opens the issues of the invented `hermes` repository. |
| `HERMES_SCREEN=issue` | Opens the first issue of the invented `hermes` repository. |
| `HERMES_SCREEN=search` | Starts on the Search tab with a query typed. The On GitHub section shows invented results. |
| `HERMES_SCREEN=relays` | Opens the Relays sheet, with an invented relay in each state and one that isn't joined. |
| `HERMES_SCREEN=relay-badge` | Adds the same relays and opens the Inbox, where the avatar button shows its badge. |
| `HERMES_SCREEN=relay-offer` | Asks whether to join two invented relays, one after the other. |
| `HERMES_SCREEN=notifications` | Opens the Notifications sheet with notifications on. |
| `HERMES_SCREEN=notifications-denied` | Opens the same sheet, with notifications turned off in iOS's settings. |
| `HERMES_SCREEN=notifications-no-relay` | Opens the same sheet, without a relay that sends notifications. |
| `HERMES_SCREEN=notification-offer` | Asks whether to get notifications through an invented relay. |

The invented pull requests each have a description, comments, review threads,
commits, checks, and a merge state. They share one invented diff: Markdown,
Swift, and TypeScript changes, a long added file, a renamed file, a deleted
file, and a lockfile whose diff GitHub didn't send. The demo has the whole text of two of the changed files,
`Sources/StateKit/Polling.swift` and `plans/polling.md`, so only their diffs
show hidden lines, the whole file, and the rendered diff. One repository has invented issues, and four of the pull
requests form a stack whose bottom pull request is merged. The invented review
has two pending comments, saved in a temporary directory that each launch
creates. The invented threads include a resolved thread, a thread on a range of
lines, and a thread on a deleted line. Reactions appear on a pull request's description, first comment,
review, and one thread comment, and on the first comment of each issue.

`DemoChecks` responds to requests for a check's log, steps, and summary with
invented data. It returns a 403 error for every request to run a job again, so
the demo shows the app's error alert.

GitHub rejects the invented users' tokens. Any other control that writes to GitHub,
such as a viewed circle or Submit, sends a request with an invented token. The
app then signs that user out, as it does after any rejected token.

To load the lists with the token that `gh` has, without printing the token:

```sh
SIMCTL_CHILD_HERMES_TOKEN="$(gh auth token)" xcrun simctl launch booted com.coderinserepeat.hermes
```

A build launched this way writes to GitHub as that user, like a build after a
normal sign-in. When you test it, open a pull request in
`bojanrajkovic/hermes-playground` by its link, and write only there.

### Versions

The app has the Mac app's version: `make` passes `VERSION` to XcodeGen, which
writes it as the marketing version. `VERSION` is the release tag at `HEAD`, or
the `VERSION` file when `HEAD` has no tag.

The build number is 1 in a simulator build. `make ios-archive` sets it to the
current time in UTC, as `YYYYMMDDHHMM`, because App Store Connect rejects a
build number that it already has for a version.

### Signing and TestFlight

A developer uploads a build from their Mac:

```sh
make testflight
```

Xcode signs the archive with the Apple account that is signed in to it.
`project.yml` sets the team, and signing is automatic:
`xcodebuild -allowProvisioningUpdates` lets Xcode create the certificate and
provisioning profiles that it needs. The profiles must allow
[the entitlements](#the-app) of the app and the notification extension.
`Mobile/ExportOptions.plist` configures the
export to upload to App Store Connect and to keep the archive's build number.

CI builds the app for the simulator and never uploads it, because the public
repository doesn't store Apple credentials.

The Info.plist sets `ITSAppUsesNonExemptEncryption` to false, so App Store
Connect doesn't ask about export compliance for each build. Hermes uses only
the encryption that iOS provides.

`scripts/make-icon.swift` draws the app icon, as it draws the Mac app's. It
writes the iOS icon as one opaque 1024-pixel square into the asset catalog,
and iOS rounds the corners. Git ignores the file, and `make
ios-project` draws it when it's missing.

## Sign-in

An iOS app can't run `gh`, so Hermes signs in with GitHub's device flow, called
device sign-in here, through an OAuth App registered for Hermes. The app shows a code, the user enters it at
`github.com/login/device`, and GitHub answers the app's next poll with the
user's tokens. `DeviceSignIn` in `GitHubKit` sends the requests.

Device sign-in needs only the OAuth App's client ID, so the app ships without
a client secret. GitHub treats the client ID as public, and `DeviceSignIn`
stores it as a constant. The app requests the scopes `repo`, `read:org`, and
`workflow`: `gh` requests the first two, and `workflow` lets the app re-run
jobs.

```mermaid
sequenceDiagram
    actor U as User
    participant A as Hermes
    participant G as github.com
    participant K as Keychain
    U->>A: Sign In with GitHub
    A->>G: POST /login/device/code (client ID, scopes)
    G-->>A: device code, user code, polling interval, expiry
    A-->>U: shows the user code
    U->>G: enters the code at /login/device and approves
    loop every interval
        A->>G: POST /login/oauth/access_token (device code)
        G-->>A: authorization_pending
    end
    G-->>A: access token, refresh token, and their lifetimes
    A->>G: GET api.github.com/user
    A->>K: saves the sign-in
```

`DeviceSignIn.step(after:interval:codeExpiresAt:now:)` decides what follows
each poll:

| GitHub's answer | What the app does |
|-----------------|-------------------|
| A token pair | Loads the user's profile and saves the sign-in. |
| `authorization_pending` | Polls again after the same interval. |
| `slow_down` | Polls again after the interval that GitHub sends with `slow_down`. When GitHub omits the interval, the app adds 5 seconds to the current one. |
| `expired_token` | Stops. The user didn't enter the code in time. |
| `access_denied` | Stops. The user cancelled on GitHub. |
| Any other error | Stops with GitHub's description of it. |
| A failed poll | Polls again until the code expires. A poll fails when the network is down or GitHub returns an HTTP error. iOS suspends the app while the user approves in a browser, so a poll can fail then. |

The Keychain stores a token pair under the user's login, so the app can't save
the pair until the user's profile loads. When the profile request fails,
`AccountsModel` keeps the pair in memory, and Try Again sends only the profile
request. If GitHub rejected the access token with HTTP 401, or the user
cancelled, the next sign-in requests a new code.

### Tokens

The OAuth App issues tokens that expire. An access token lasts about eight
hours. A refresh token lasts six months and works once: a refresh returns a new
pair, and the old pair stops working.

`TokenStore`, an actor in `GitHubKit`, stores the sign-ins. A `SignIn` is a
user's login, numeric ID, name, and avatar URL with their token pair and both
expiry times. A push identifies its user by a hash of the ID. When a stored
sign-in has no ID, `TokenStore.addMissingUserIDs()` loads it.

`KeychainStorage` stores each sign-in as one Keychain item: a generic
password under the service `com.coderinserepeat.hermes.github`, with the login
as its account. The items stay on the device, because a refresh token works
once and two devices can't share it. They're in a Keychain group that the app
shares with [the notification extension](notifications.md#an-alert). At launch,
`KeychainStorage.moveToSharedGroup()` moves any item that is outside the group
into it.

A `GitHubClient` made with `init(login:tokens:)` requests a token from the
store before every request and doesn't cache it. What the store does depends
on the state of the user's token pair, which `UserToken.freshness(now:)`
returns:

```mermaid
stateDiagram-v2
    [*] --> Usable: the sign-in is saved
    Usable --> NeedsRefresh: five minutes before the access token expires
    Usable --> NeedsRefresh: GitHub rejects the access token with HTTP 401
    NeedsRefresh --> Usable: GitHub sends a new pair, and the store saves it
    NeedsRefresh --> SignedOut: GitHub returns bad_refresh_token
    NeedsRefresh --> SignedOut: the refresh token has expired
    NeedsRefresh --> NeedsRefresh: the refresh fails for any other reason
    Usable --> SignedOut: the user signs out
    SignedOut --> [*]
```

- **Usable.** The store returns the stored access token.
- **Needs refresh.** The store exchanges the refresh token for a new pair, saves
  the pair to the Keychain, and then returns the new access token. Callers
  that arrive during a refresh wait for its result, so each user has one
  refresh running at most. GitHub refreshes a token from device sign-in
  without a client secret.
- **Signed out.** The refresh token's expiry time passed, or GitHub returned
  `bad_refresh_token` for the refresh. GitHub returns that error when the
  refresh token is invalid or expired. The store deletes the Keychain item,
  reports the login on its `signOuts` stream, and throws
  `GitHubError.signedOut`.

The app and the notification extension are two processes, and each has a
`TokenStore`. If both sent the same refresh token, GitHub would reject the second
request and the user would be signed out. So each refresh takes `FileLock`,
which locks a file in the App Group's container. It then reads the sign-in again
before it sends the refresh token:

```mermaid
flowchart TD
    Lock["Wait for the lock"] --> Read["Read the sign-in from the Keychain"]
    Read --> Step{"TokenStore.step"}
    Step -->|"The other process refreshed it"| Use["Use the stored token"]
    Step -->|"Still needs a refresh"| Refresh["Send the refresh token, save the new pair"]
    Step -->|"The refresh token expired"| Out["Sign the user out"]
    Use --> Release["Release the lock"]
    Refresh --> Release
    Out --> Release
```

If iOS ends the extension after GitHub returns the new pair but before the
extension saves it, the user has to sign in again.

GitHub rejects an access token with HTTP 401 when the user revokes Hermes in
GitHub's settings. The request fails, and the client has the store refresh
that user's tokens. GitHub rejects the refresh token of a revoked sign-in too,
so the store signs the user out.

When a refresh fails with a network error, an HTTP error, or any OAuth error
other than `bad_refresh_token`, the store keeps the sign-in and throws the
error. The next request tries the refresh again. If GitHub accepted the refresh
token but its response was lost, GitHub rejects the next refresh, and the user
has to sign in again. `DeviceSignIn.step(afterRefresh:)` decides which OAuth
errors sign the user out.

### Accounts

More than one user can be signed in. `AccountsModel` in `AccountsUI` lists the
sign-ins, sorted by login, and sets the current user, which is the user that
the app shows. It stores the current user's login in `UserDefaults` and
creates that user's `GitHubClient`.

- **Nobody is signed in.** `RootView` shows `SignedOutView`, whose button
  starts a sign-in.
- **A sign-in is in progress.** A sheet shows the code, a button that copies
  the code and opens GitHub, and the time when the code expires. When the
  sign-in fails, the sheet shows the reason and a Try Again button. The Cancel
  button cancels the sign-in.
- **Somebody is signed in.** An avatar button beside the Inbox's title
  opens the account menu. The menu has a picker for the owner whose lists show.
  It also switches between users, adds a user, signs the current user out, and
  opens [the ignore list](#ignored-repositories), [the relays](#relays), and
  [the notification switches](notifications.md#turning-notifications-on). After a sign-out, the app shows the next signed-in user,
  or the signed-out screen when nobody else is signed in. A sign-out deletes
  the tokens from the device and leaves them valid on GitHub until they
  expire, because revoking a token needs the client secret. The app also
  [forgets the relays](relay-client.md#on-iphone-and-ipad) that the user joined.

The model listens to the store's `signOuts` stream, and removes a user from
the list when GitHub rejects that user's refresh token. When the app comes to the front,
`RootView` calls `AccountsModel.refreshCurrent()`, which refreshes tokens that
are about to expire. A user whose refresh token stopped working then sees the
signed-out screen before a request fails.

To watch sign-ins and refreshes, run
`log stream --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "sign-in"'`.
The log never contains a token.

## Lists

After sign-in, `RootView` shows `MainView`, which has these tabs:

| Tab | What it shows |
|-----|---------------|
| Inbox | The owner's open pull requests under one Inbox filter, grouped by repository. Needs You, the attention list, is selected at launch. See [The Inbox](#the-inbox). |
| Repositories | The owner's repositories that have an open pull request or an open issue. A tap on a repository shows its pull requests and its issues. See [Issues](#issues). |
| Search | The owner's loaded pull requests and issues, found by title or by a reference such as `repo#123`, and the results of GitHub's search. See [Search](#search). |

### The Inbox

The large title is the current filter's title. A tap on it opens a menu of the
six filters, each with its count. `InboxView` hides the navigation bar and
draws its own bar above the list. That bar has the large title with its menu and,
on the same line, the avatar button that opens the account menu. When the lists
show an organization, the organization's login is under the title. A separator
divides the bar from the list. The bar stays in place while the list scrolls.

`InboxView` draws its own bar because the navigation bar can't show a large title that
has a menu and stays in place. iOS shows a `toolbarTitleMenu` only on an inline
title. A menu in the toolbar's `largeTitle` placement scrolls away with the list, and
VoiceOver can't reach it.

A folded iPhone Duo also hides an inline title as the list scrolls. The phone puts the
toolbar buttons at the side of the screen, so the navigation bar contains only the
title. A screen with an inline title can keep it in place with
`toolbarMinimizationBehavior(.never, for: .navigationBar)`, as `FilesDiffView` does.

Each repository has a header with its name, a lock if it's private, and the
number of its pull requests under the filter. If a pull request under Needs You
is in a stack, the list shows the whole stack, but the header's count includes
only the pull requests that have a reason. The headers' counts therefore add up
to the count in the menu.

The list uses the inset grouped style, so each repository's rows are in one
rounded card, and the repository's header is above the card. A stack's row is in
the card, with the stack's pull requests indented under it. In this style, a header
scrolls away with its rows.

A tap on a header collapses or expands the repository.
`UserModel.collapsedRepositories` stores the collapsed repositories for
every filter. The set is only in memory, so every repository is expanded at
launch.

### Owners

The lists show one owner at a time: the signed-in user, or one of the user's
organizations. The Mac shows one account per window in the same way. When the
user belongs to an organization, the account menu has a picker of owners, and
`ViewerProfile.accounts` in `GitHubKit` supplies its rows. The Inbox,
Repositories, and Search screens show the owner's login under the title only
when the owner is an organization.

`UserModel` stores the selected owner's login in `UserDefaults`, under a key
for each user. At launch the app shows the saved owner, or the user's own
account if the user has left that organization. Picking another owner closes
the pull request or issue that each tab has open and returns each tab to its
first screen.

### The store

`AppModel` creates a `UserModel` for the current user, and a new one when the
current user changes. A `UserModel` owns that user's `GitHubStore`, and every
list reads its rows from the store, as on the Mac. The store reloads its
`watched` pull requests by ID on each refresh. On iOS, the store watches the
pull request that is open in each tab and every pull request in the selected
owner's attention list. That list includes the stack members that don't need
the user's attention. The store reloads an open issue when it reloads the issue list of
the issue's repository.

The store's cache works as [store.md](store.md#cache-between-launches)
describes. A `UserModel` restores the cache in its initializer, and `RootView`
saves the cache when the app goes to the background. The app also saves it after
[a silent push](notifications.md#a-silent-push). `AppModel` deletes the cache
when the user signs out or the app shows another user.

### Rows

The lists come from the code that builds the Mac's lists:

- `InboxFilter.list` in `StateKit` returns a filter's pull requests grouped by
  repository, with each stack as one group, and the attention reason for each
  pull request. Under Needs You, the repository with the most urgent pull
  request comes first. The other filters keep the account's repository order.
- `repositorySections` in `StateKit` returns the repositories and each one's
  pull requests.
- `PullRequestRow`, `StackRow`, `RepositoryRow`, and `IssueRow` in `HermesUI`
  draw the rows.

`ItemRow` in `HermesUI` lays out pull request rows and issue rows on iOS. The
title and the details are on the left. The status icon is on the right, with
the item's age under it. Details that don't fit on one line wrap onto the next.
A pull request's details are:

- the author's avatar and the pull request's number
- the line counts
- a badge for the attention reason, with a color for each reason
- a Draft badge
- the review decision
- a conflict icon

At an accessibility text size, the icon and the age move under the title,
before the details. Beside the title, they would leave too little width for one
word in the list pane.

The Inbox, a repository's two lists, and the stack page show their rows in
cards. The Repositories and Search tabs use plain lists.
`cardRowFill(_:)` draws the open item's highlight and the fill behind a stack's row
over the card's color.

The iOS lists differ from the Mac's:

- The Repositories tab and a repository's page show every open pull request.
  The Inbox hides a bot pull request unless the pull request has a failed check
  or conflicts; only the Inbox's Bots and All filters show every bot pull
  request. The setting that shows every bot pull request exists only on the Mac.
- A stack always shows its pull requests.

The Inbox menu's count for All can be smaller than the number of results from
GitHub's search for the owner's open pull requests
(`is:pr is:open user:<owner>`). The menu's count leaves out:

- a pull request in an archived repository
- a pull request in an [ignored repository](#ignored-repositories)
- a pull request in a repository that the user can't push to, unless the pull
  request involves the user

Both numbers include drafts.

### Ignored repositories

The iOS app and the Mac app share one list of ignored repositories, which syncs
through iCloud. [store.md](store.md#the-ignore-list) describes the sync. The
list applies to every signed-in user.

`UserModel.pullRequests` and `UserModel.repositories` leave out the ignored
repositories. The Inbox, the Repositories tab, and the code that picks which
pull requests to reload by ID read these two properties. Search leaves out the ignored
repositories too, unless the text names one, as in `owner/repo#123` or
`repo:owner/repo`. A link to an ignored repository, or to its pull request or
issue, still opens in the app.

The user manages the list in two places:

- **A swipe on a row of the Repositories tab** shows an Ignore button.
- **Ignored Repositories… in the account menu** opens
  `IgnoredRepositoriesView`. The sheet lists the ignored repositories, and
  swiping a repository shows a Stop Ignoring button. Below that list are the
  other repositories that the app has loaded. Tapping a repository there
  ignores it. A search field filters both lists.

### Relays

A [relay](relay-client.md) sends each change on GitHub to the app over a
WebSocket, so the change shows in about two seconds. Relays… in the account menu
opens `RelaysView`, the sheet that lists the relays. The avatar button has a red
dot while a relay needs the user's attention.
[relay-client.md](relay-client.md#on-iphone-and-ipad) describes how the app
joins a relay, signs in, and connects again when the app comes to the front.

### Keeping the lists fresh

The store polls GitHub for the selected owner's lists while the tabs are on
screen,
because `MainView` applies `.showing(.account(owner), in: store)`. The owner's
lists reload when the user pulls a list down, or taps the Try Again button
that shows when the first load fails. When the app returns from the background,
the store reloads the lists. When the app was only inactive, such as behind
Control Center, the store reloads them if they are stale. If a reload fails, a row above the pull requests shows the
error, and the pull requests from the last load stay listed.

### Opening a pull request or an issue

A tap on a row opens the pull request or the issue. `UserModel` stores the
open item of each tab as an `ItemKey`. `ItemPage` shows the issue's page when
the store has an issue for the key, and the pull request's page otherwise.
The screen's width decides where `MainView` shows the page:

```mermaid
graph LR
    subgraph narrow["Compact width: folded phone"]
        L1[Tab's list] -->|push| P1[Pull request or issue]
    end
    subgraph wide["Regular width: unfolded phone, iPad"]
        L2["Tabs in a 320 pt pane"] --- P2["Pull request or issue fills the rest"]
    end
```

- **Compact width.** The tab's navigation stack pushes the page above the
  list that the user tapped.
- **Regular width.** The tabs sit in a pane `Theme.listPaneWidth` wide, with
  the tab bar under the list, and the open item's page fills the rest of the
  screen.
  The open item's row is highlighted. The pane's rows leave out the line
  counts. The user can hide the pane. See
  [Hiding the list pane](#hiding-the-list-pane).

`MainView` calls `TabPage.path` to compute the path of each tab's navigation
stack. The path depends on the tab's open item, the screen's width, and
whether the item's files show. SwiftUI sets the path only when the user pushes
a page or goes back, and `TabPage.closed` then returns what to close.

Don't push the item or its files with a `navigationDestination(isPresented:)`
or `navigationDestination(item:)` binding. SwiftUI clears such a binding both
when the user goes back and when a change of width removes the page. The app
can't tell the two apart, so it would close the item or the files when the
width changes. iOS can change an app's width in the background, to take
pictures for the app switcher.

A page opens another item through the `openURL` action, with the item's
`hermes://` link from `ItemKey.appURL`. The stack page, an issue's linked pull
requests, and a Search row for an item that isn't loaded all open an item
with this link, so the app handles the item as it handles the target of any
other link. See [Links](#links).

### Hiding the list pane

On a wide screen, a sidebar button hides or shows the list pane. The button is
at the top left of the open item's page and of its changed files. While the
pane is hidden, the tab bar is hidden too, and the page fills the screen.
`ListPane.isHidden` decides whether the pane is hidden:

| Selected tab | Window | Pane |
|---|---|---|
| Nothing open | Any shape | Shown, without a sidebar button |
| An item or its files open | Portrait | Hidden, unless the user showed it |
| An item or its files open | Landscape | Shown, unless the user hid it |

A window is in portrait when it is taller than it is wide, whatever the
device's orientation is.

The app clears the user's choice when the window changes between portrait and
landscape. In portrait, it also clears the choice when the user opens another
item or the files, so the pane hides again. When the user selects a tab, the
pane stays visible, even if that tab has an item open. The choice is lost when the app
quits.

The hidden pane stays in the view hierarchy, past the leading edge of the
window. The tabs therefore keep their navigation stacks, their scroll
positions, and the Inbox filter.

The sidebar button is on the first page of the navigation stack. Pages pushed
after the first, such as the checks or a whole file, have the Back button
there instead.

### Animations beside the list pane

On a wide screen, `MainView` animates these changes:

| Change | Animation | With Reduce Motion |
|---|---|---|
| The files open or close | Crossfade | Crossfade |
| Another item opens | Crossfade | Crossfade |
| The list pane hides or shows | The page slides with the pane | None |

The slide uses `Theme.pushSpring`, which matches the animation that a
navigation stack uses to push a page. When the files open or close, the list
pane pushes or pops the pull request's page. The files and the
page beside the pane crossfade because, if they slid, the pull request's page
would move in two places at once.

### Issues

A repository's screen in the Repositories tab has two lists, Pull Requests and
Issues, and a segmented picker that switches between them. The picker stays in
place while the list scrolls, and each segment shows its list's count. A
repository with no open pull request starts on Issues.

`IssueRows` lists the repository's open issues from the store, a page at a
time. The next page loads when the last row scrolls into view, and that row
shows how many of the issues have loaded. On each refresh of the owner's
lists, the store also reloads the issue lists that it has loaded.

`IssuePage` shows one issue.

- **The header** shows the title and number, the repository, the author, when
  the issue last changed, the labels, and the assignees. Only a closed issue has a
  [status line](#the-status-line), which shows "Closed".
- **The description and comments** use the card that draws a comment on the
  pull request page. The page loads them when it opens, and again when the
  issue's update time changes. GitHub returns the first 100 comments.
- **Linked Pull Requests** lists the pull requests that close the issue. A tap
  opens the pull request in the app. A linked pull request can be in another
  repository, so `LinkedPullRequest` stores its repository too.

The [comment box](#the-comment-box) is at the bottom of the page. A pull down
reloads the issue, its description, and its comments.

## The pull request page

`PullRequestPage` in `MobileShell` is one scrolling page. It reads the pull
request, its detail, and its checks from the store.

```mermaid
graph TD
    Page["PullRequestPage<br/>title, author, branches, status line"] --> Buttons["ReviewAndMerge<br/>Review button, Merge menu"]
    Page --> Rows
    subgraph Rows["Rows"]
        Files["Files changed"]
        Checks["Checks"]
        Stack["Stack, for a stacked pull request"]
    end
    Page --> Timeline["PullRequestTimeline<br/>description, review requests, activity, commits"]
    Files -->|opens| FilesChangedPage["FilesChangedPage: see Files and diff"]
    Checks -->|push| ChecksList["ChecksList in ChecksUI"]
    Stack -->|push| StackPage["StackPage"]
```

- **The header** is `ItemHeader`, which the issue page also uses. It shows the
  title and number, the repository, the author, and when the pull request last
  changed. Under them are the head and base branches, and then the
  [status line](#the-status-line).
- **The Review button and the Merge menu** are under the status line of an open
  pull request. See [Finishing a review](#finishing-a-review) and
  [Merging](#merging).
- **The rows** each show a summary and open a page. Files changed shows how
  many files the user has marked as viewed and the line counts. Checks shows
  how many checks passed, failed, or are still running. That summary wraps when
  the row is too narrow. Stack shows the pull request's position in its stack,
  and only a stacked pull request has it.
  `PullRequestRoute` lists the pages that Checks and Stack push.
  [The stack page](#the-stack-page) describes `StackPage`. Files changed opens
  the changed files: see [Files and diff](#files-and-diff).
- **The timeline** is `PullRequestTimeline`. It shows, in the order of the
  Mac's Conversation tab, the description, the requested reviewers, the
  activity, and the commits. The page's `ConversationScroll` creates the rows
  lazily. See [Markdown](#markdown). `activity(of:)` in `GitHubKit` returns the
  activity, which is the comments, the reviews, and the review threads, sorted
  by date. A thread is sorted by the date of its first comment, and a resolved
  thread starts collapsed. The user replies to a thread from its card in the
  diff, not from the timeline.
- **Reactions** show as a row of chips under the text of a description, a
  comment, or a review. Tapping a chip adds or removes the user's reaction,
  and the smiley button in the card's header lists GitHub's eight reactions.
  The issue page and the diff's comment cards show the same two views,
  `ReactionBar` and `ReactionButton` in `HermesUI`. On iOS, `ReactionButton`
  wraps a `UIButton`, because the lists create reaction buttons during a scroll
  and a SwiftUI `Menu` takes longer to create.
  [store.md](store.md#which-answer-wins) describes how the store sends a
  reaction.
- **The comment box** is at the bottom of the page. See
  [The comment box](#the-comment-box).
- **At an accessibility text size**, the Merge menu is under the Review button,
  each row's summary is under its title, and the status line wraps.
  Without these changes, the page would be wider than the list pane.
- **The More menu** is in the navigation bar. Share… opens the system share
  sheet with the pull request's github.com link, Copy Link puts the link on the
  pasteboard, and Open on GitHub opens the pull request in the browser. The
  issue page has the same menu. A long press on a pull request or issue row in
  a list opens a menu with the same three actions.

The store polls GitHub for the pull request while the page is on screen,
because the page applies `.showing(.pullRequest(key), in: store)`. A pull down reloads the pull
request, its detail, and its checks. When the detail fails to load, the
timeline shows the error with a Try Again button.

### The status line

The status line says what blocks the pull request from merging. It has a colored
dot, then the strongest blocker in bold, then the other blockers, each in its own
color. VoiceOver reads the line as one element. `pullRequestStatus` in `StateKit`
chooses the blockers and their order, and `StatusLine` in `MobileShell` draws them.

| Order | Text | Color |
|-------|------|-------|
| 1 | Waiting for a review, when the review is requested from the user | orange |
| 2 | Changes requested | red |
| 3 | 2 checks failing | red |
| 3 | Required check missing | orange |
| 4 | Conflicts with main | red |
| 5 | Needs rebase, or Behind main | red |
| 6 | Waiting for a review, when it isn't requested from the user | orange |
| 7 | Checks running | orange |
| 8 | Draft | gray |

Rows 1 to 6 follow the order of `AttentionReason`, so the page and the Inbox agree
on the strongest blocker. The status line leaves out failed checks that aren't
required. The Checks row counts every failed check.

When no blocker in the table applies, the line shows one of these:

| Text | Color | When |
|------|-------|------|
| Ready to merge | green | GitHub allows the merge, and the user can push to the repository |
| You can't merge in this repository | gray | Nothing else blocks the merge, but the user can't push to the repository |
| Merge requirements not met | orange | GitHub blocks the merge for a reason that the app doesn't load, such as an unresolved conversation |
| Checking whether this can merge | gray | The merge state hasn't loaded, or GitHub is still computing it |

A merged pull request shows only "Merged", in purple. A pull request that was closed
without merging shows only "Closed", in red.

### The comment box

`commentBox(on:subjectID:)` in `MobileShell` adds a text field and a Send
button to the pull request's page and to the issue's page. The comment isn't
part of a review. The box stays at the bottom of the page while the
page scrolls, because a long conversation would otherwise hide it. It moves up
with the keyboard, and a drag on the page closes the keyboard. The field grows
to `Theme.commentBoxMaxLines` lines, and then its text scrolls.

`CommentDraft` in `StateKit` stores the text and sends it. The Mac's comment
box uses it too. When GitHub accepts the comment, the store adds it to the
conversation. When the request fails, an alert shows the reason and the text
stays in the box. The app saves unsent text in the user's directory, with the
pending reviews.

`UserModel` keeps one `CommentDraft` for each item. If the page moves between
the list pane and the rest of the screen during a request, it still uses the
same draft, so the user can't send the comment twice.

### Markdown

`MarkdownView` in `MarkdownUI` draws a description or a comment. It hosts the
bundled page in a `WKWebView`, as on the Mac. The web view is as tall as the
Markdown, so the screen scrolls and the web view doesn't. A link opens
through SwiftUI's `openURL` action, which `MainView` sets. See [Links](#links).

By default, a `MarkdownView` creates a web view when it appears and discards the
web view when it goes away. Creating a web view during a scroll drops frames, so
the pull request page, the issue page, the diff, and the whole-file page each put
a `MarkdownWebViewPool` in the environment. Every `MarkdownView` on those screens
takes its web view from the pool and returns the web view when it goes away.

All of these screens except the diff also call the pool's `warm(for:)` when they
open. That method creates a web view for each comment, up to `warmLimit`, and
loads the HTML page in each web view. The first comments then don't wait for
either step. The diff prepares its cards instead. See [the diff](#the-diff).

On the pull request page and the issue page, two views from `MobileShell` show the
comments. `ConversationScroll` is the scroll view. It creates its rows lazily, so a
comment takes a web view from the pool only when the comment is near the screen.
`ConversationText` shows a comment's text.

A comment's height is unknown until its web view renders it. On the screens
with a pool, `EstimatedMarkdownView` shows the comment. Until the render finishes, it
uses the height in `MarkdownHeights`: the height from the last render at that width, or an
estimate from the length of the text. The view is empty for the first 100 ms, because
most comments render within that time and laying out the source would slow the scroll. If
the render takes longer, the view shows the Markdown source until the render finishes. While a comment's images
load, its view can grow but not shrink. An image's height can be 0 until it loads. If
the view shrank to fit, it would grow again after the image loaded, and the rows on
the screen would move.

When a web view goes back to the pool, `MarkdownWebController.reset()` empties the page,
scrolls it to the top, and removes the handlers for heights, links, and
images. The next view sets its own handlers. It stays invisible until its
Markdown has rendered, so the previous comment never shows.

Tapping an image opens it in a sheet with `SFSafariViewController`, the system's
in-app browser, where the user can pinch to zoom. An image inside a link opens
the link instead.

The in-app browser can't read the app's token or Safari's cookies. So for an
image on github.com, `ImageSheet` first calls the `signImageURL` environment
action, which requests a URL that loads without a github.com session. If GitHub
doesn't sign the URL, the sheet opens the original URL, and the user can sign in
to github.com there. The Markdown page loads attached images the same way on iOS
and on the Mac. See
[Images attached on github.com](github.md#images-attached-on-githubcom).

### Checks

`ChecksList` in `ChecksUI` lists the checks of the head commit, grouped by
workflow, with each check's state and duration. `CheckList.grouped` groups
them, as on the Mac. The list polls while it is on screen, and a pull down
reloads it. `ChecksCount` draws the Checks row's summary.

A tap on a check pushes `CheckPage`, or opens the check's link in the browser
when the app has nothing to show. `Check.mayHaveContent` makes that choice using
only the data that the list has loaded:

| Check | Tap |
|-------|-----|
| A GitHub Actions job | Pushes the page |
| A skipped job, which has no log | Opens the link |
| A check run of another app | Pushes the page, because only a request for the check run tells whether it has a summary |
| A legacy status, or a required check that nothing reported | Opens the link, if it has one |

Above the content, the page shows the check's name, state, and duration, and a
button that opens the check in the browser. `CheckDetailModel` loads the
content on both platforms:

```mermaid
stateDiagram-v2
    state "Steps, reloaded every 5 seconds" as Steps
    state "No log: Retry and Open on GitHub" as NoLog
    [*] --> Steps: queued or running job
    [*] --> Log: finished job
    [*] --> Summary: check run of another app
    Steps --> Log: the job finishes
    Log --> NoLog: GitHub has no log
```

A failed job's page shows Re-run Job as an icon button beside the button that
opens the check in the browser. The list ends with a Re-run Failed
Jobs button when it has a job that can run again. Both apps use
`Check.canRerun` and `CheckList.rerunnableRuns` to decide when to show these
buttons. `ChecksModel` sends the request and then reloads the list. If the
request fails, an alert shows the error from GitHub. GitHub assigns a new ID to
a job that runs again, so `CheckList.current` finds the new attempt in the
reloaded list and the page switches to it.

`LogView` shows the log in a `UITextView` that uses TextKit 1. TextKit 1
supports non-contiguous layout, so the view doesn't have to lay out a long log
all at once. The log view differs from the Mac's in these ways:

- **Wrapping.** Lines wrap by default. A `UITextView` scrolls only up and
  down. When wrapping is off, the text view is as wide as the longest row, and
  a scroll view around it scrolls sideways.
- **Find.** The log uses the system's find bar. `LogFindSession` connects the
  bar to the search that both platforms share, so Find also searches collapsed
  groups. `LogLayoutManager` tints the matches.
- **Symbols.** The system font draws a symbol such as ✔ as an emoji, without
  the log's color. `LogRenderer.symbols` finds those characters, and the log
  shows them in Menlo.
- **Content height.** UIKit estimates the height of text that isn't laid out
  yet. If the estimate is too small, UIKit doesn't draw the rows past it.
  `LogUITextView` corrects the height after each layout.

### The stack page

`StackPage` lists the pull requests of a stack, bottom first, under the
stack's row. The current pull request's row is highlighted. A tap on another
row shows that pull request's page in place of the current one. On the
folding iPhone, the system puts the status bar and the buttons beside the page.
The rows of a plain list extend to the edge on that side, so the list uses the
inset grouped style, as the Checks page does.

The iOS app can't run `git`, so the members come from GitHub alone.
`GitHubStore.loadStack(of:)` requests the stack's pull request numbers, loads
the members that the owner's open list doesn't have, and stores the order in
the store's `stacks` table. So the page also lists the merged and closed
members. Until the request finishes, and when it fails, the page lists the
members in the open list. When a member fails to load, a row above the list
shows its number. The store keeps its copy of a merged member and doesn't
load it again.

```mermaid
sequenceDiagram
    participant P as StackPage
    participant S as GitHubStore
    participant G as GitHub
    P->>S: loadStack(of: pull request)
    S->>G: the stack's pull request numbers
    G-->>S: numbers, bottom first
    S->>G: each member that the open list doesn't have
    G-->>S: merged and closed members
    S-->>P: stackMembers(of:) returns every member, bottom first
```

## Files and diff

The Files changed row opens the pull request's changed files, in one scroll
that has every file's diff. `ChangedFiles` in `DiffUI` is their model. It
stores the `DiffModel` that the Mac uses, the row at the top of the scroll,
and which page or sheet is open over the scroll. `UserModel` creates one `ChangedFiles` for
the pull request that a tab has open, and the pages read it through the
`tabFiles` environment value. The pull request's page and its files share
that instance, and two tabs that have the same pull request open share it too.
The review's pending comments then have one model, and only that model writes
the file that stores them.
The screen's width decides where the files show:

```mermaid
graph LR
    subgraph narrow["Compact width: folded phone"]
        P1[Pull request] -->|push| D1[Files]
    end
    subgraph wide["Regular width: unfolded phone, iPad"]
        L2["Tab's list"] -->|push, in the 320 pt pane| P2[Pull request]
        P2 --- D2["Files fill the rest"]
    end
```

- **Compact width.** The tab's navigation stack pushes `FilesChangedPage` above
  the pull request's page. Going back closes the files.
- **Regular width.** The pull request's page moves into the list pane, and
  `FilesChangedPage` takes its place beside the pane. Going back in the list
  pane closes the files, and the pull request's page shows beside the pane
  again.
- **A change of width.** The files stay open, because the pages read them from
  `UserModel`. After a change of width, or after the user closes and reopens
  the files, the scroll starts at the row that was last at its top.
- **Loading.** `MainView` runs `ChangedFiles.run()` for the selected tab.
  `run()` loads the diff and reloads it when the pull request's head commit
  changes. When the user comes back to the tab, the app shows the loaded diff
  and reloads it only if the head commit has changed. The pages apply
  `.showing(.pullRequest(key), in: store)`, so the store polls for new commits
  and review threads while a page is on screen.
  When a tab opens another pull request or closes its pull request, its files
  close.

### The file list

The Jump to File button in the navigation bar opens `ChangedFilesList` in a
sheet. It lists the files in the diff's order, without folders. A row shows
the kind of change, the file's name and directory, the counts of added and
deleted lines, how many review comments the file's diff has, and how many of
the user's pending comments. The row of a file at the repository's root omits
the directory. The field above the list filters the files by path. A tap on a
row closes the sheet, scrolls to the file, and expands it.

### The diff

`FilesDiffView` shows every file in the unified or the
[side-by-side](#side-by-side) layout. Each row has line numbers, the change
marker, and the code, with syntax colors and the changed words emphasized. A
long line wraps. The line under the title has the viewed
count and the pull request's line counts, such as "2 of 35 viewed · +235 −62".
The navigation bar doesn't hide during a scroll, so that line is always on
screen. The Review button in the bar opens the sheet that submits the review.

```mermaid
graph TD
    FileModel["FileModel.rows<br/>the Mac's row models"] --> Sections["DiffSection<br/>one for each file"]
    Sections --> Layout["DiffScrollLayout<br/>where each header and row is"]
    Layout --> View["DiffCollectionView<br/>UICollectionView, one section per file"]
    View --> Header["FileHeader<br/>SwiftUI, in a hosting cell"]
    View --> Line["LineRowCell<br/>draws itself"]
    View --> Hunk["HunkRow<br/>SwiftUI, in a hosting cell"]
    View --> Notice["NoticeRow<br/>SwiftUI, in a hosting cell"]
    View --> Card["ReviewCardView<br/>SwiftUI, kept by DiffCards"]
    Line --> Painter["LineRowPainter"]
    Mac["NativeLineCell on the Mac"] --> Painter
    Painter --> Sides["lineSides, lineRowHeight"]
    Layout --> Sides
```

- **Headers.** Each file has a header, which sticks to the top while the
  file's rows scroll under it. The header shows the same details as the file's
  row in the file list. A tap on the header collapses or expands the file. The
  header's menu has Open File and, for a Markdown file, Rendered. The header's
  text stops growing at the largest standard text size, because the text has
  to fit beside the buttons.
- **Viewed files.** A tap on the circle in a header or in the file list marks
  the file as viewed on GitHub, and a second tap removes the mark. A viewed
  file has a dimmed name and a filled circle, and it is collapsed until the
  user expands it. `DiffModel` sends the mark through the store, as on the
  Mac. When GitHub refuses a mark, the store takes it back, and a bar at the
  bottom of the screen shows GitHub's reason for three seconds.
- **Rows.** The collection view shows the rows that `FileModel` builds for the
  Mac's table. `lineSides` computes a row's sides from its text and the view's
  width, and `lineRowHeight` computes the row's height from them. So
  `DiffScrollLayout` places every row without building a cell. When one file
  changes, the app measures only that file's new rows.
- **Drawing.** `LineRowCell` draws a line with `LineRowPainter`, which the
  Mac's `NativeLineCell` also uses. The painter fills the tints and the
  comment badge, and draws the line numbers and the code with string drawing.
- **Font.** The code font is the monospaced system font at
  `Theme.codeFontSize`. That's the size of the `caption2` text style, so the
  font follows the system's text size. The size is small because a phone's diff is narrow,
  and fewer lines wrap in a small font.
- **Hunks.** The row above a hunk shows the function heading from the hunk's
  `@@` line, or the `@@` range when the heading is empty. Its buttons show the
  lines that the diff leaves out. See [File contents](#file-contents).
- **Notices.** A binary, renamed, or empty file shows the Mac's notice. When
  GitHub didn't send a file's diff, the notice says that the file is binary or
  its diff is too large. Open File still shows the file if its line counts
  aren't 0. A file
  with more lines than `largeFileLineLimit` shows a Load Diff button first.
- **Cards.** Each review thread and each pending comment is a row under its
  line. See [Comments](#comments). A comment renders in a web view, so its
  height is unknown until the render finishes. `CardHeights` stores the measured
  heights of cards by card width and text size. Until a card has been measured,
  `CardHeights` estimates the height from the length of the card's text. When the
  measured height arrives, the rows under the card move. If the card is above the
  text that the user is reading, the app also changes the scroll offset, so that
  text stays in place. A scroll in progress continues.
- **Preparing cards.** In the diff, the app creates a card's view before the
  card scrolls into view, so the comments have usually rendered by then. It
  prepares the cards that are less than two screen heights below the screen or
  less than one above it, the nearest card first, and creates at most one view
  per frame. Until a card scrolls into view, its view is in a transparent view
  behind the rows, because a web view renders only in the window. `DiffCards`
  releases a card's view when the card is more than half a screen height
  outside that range. The app stops preparing cards during a fast scroll. If a
  card scrolls into view before its comments have rendered, they show their
  Markdown source. See [Markdown](#markdown). On the whole-file page, the app doesn't
  prepare cards, but it creates web views in the pool when the page opens.
- **Loading.** The app loads the syntax colors and hidden lines of the files on
  the screen or less than one screen height away. It waits until the user
  scrolls slower than one screen height a second, because the app may
  have to request each file from GitHub. A fling doesn't load the files that it passes.
- **Updates.** When only a row's colors change, as when syntax highlighting
  arrives, the visible cells redraw in place. Any other change adds and
  removes rows without animation, and the first row under the stuck header
  stays where it is on the screen. After a push, the app finds that row by its
  text, because its line number can change. When a file collapses, its header
  stays in place instead. After the view's size changes, the row that was at
  the top is still at the top.

The iOS diff has no find bar.

### Side by side

A button in the navigation bar switches the diff between the unified and the
side-by-side layout, at any width. `FilesDiffView` stores two layouts in user
defaults: one for a compact width, which is unified at first, and one for a
regular width, which is side by side at first. The button changes only the
layout of the current width. So a folding phone can show a unified diff when it
is folded and a side-by-side diff when it is unfolded.

The left half of a row shows the old line, and the right half shows the new
line. `FileModel` builds the rows as it does for the Mac, and lines wrap in
each half. An empty half is gray.

| Part | Side by side |
|------|--------------|
| Comment badge | At the end of the half that shows its line. An unchanged line has its badge in the right half. |
| Long press | Starts a comment on the line in the pressed half. Dragging selects more lines on the same side. An empty half ignores the press. |
| Tap on an identifier | Looks up the name in the file's old version for the left half, and in the new version for the right half. |
| Card, on a regular width | Under its line, in the half that has the line's badge. |
| Card, on a compact width | As wide as the row, with a red bar on its left edge for a deleted line, or a green bar on its right edge for any other line. |

A row's ID identifies the row's new line, or the old line when the row has no
new line. When a deleted line shares its row with an added line, no row has the deleted line's
ID. `firstIndex(showing:)` in `DiffRows.swift` finds the row that shows a line
on either side. The app uses it to put a card under its line, to scroll to a
line, and to keep the user's place when the layout changes.

### Comments

The iOS views use the Mac's `ReviewModel`: its threads, its pending comments,
and the comment being written. [diff-viewer.md](diff-viewer.md) describes the
model and where it saves the pending review.

A line with review threads or pending comments shows the Mac's badge with
their count: blue for open threads, gray when every thread is resolved, and
orange when the user has a pending comment or is writing one. The code of
that line wraps before the badge.

```mermaid
graph TD
    Card["Card under a line"] -->|"Reply, Edit"| Editor["Editor sheet"]
    Tap["Tap on a line's badge"] --> Editor
    Press["Long press on a line,<br/>with or without a drag"] --> Editor
    Editor -->|Add| Pending["Pending comment<br/>saved on the device"]
    Pending --> Card
    Pending --> Finish["Finish Your Review sheet"]
    Finish -->|Submit| GitHub["One review on GitHub"]
```

- **Cards.** Each thread is a card under its line, and a thread on a range of
  lines is under the last line of the range. The card shows every comment, the user's
  pending replies, and a Reply button. The user's pending comments on the line
  follow, each in its own card. On a narrow screen, a card fills the width. On
  a wide one, it starts where the code starts and is at most
  `Theme.commentCardMaxWidth` wide. In the [side-by-side](#side-by-side)
  layout, a card can be in one half of the row. The cards read the threads from the store,
  so a new reply shows as soon as it arrives.
- **A resolved thread** collapses to one line, and a tap on that line expands
  or collapses it. The thread stays expanded while it has a pending reply. An
  unresolved thread is always expanded.
- **A tap on a badge** starts a comment on the badge's line. A tap on the end
  of the line above also counts, because a line of code is too short to tap
  reliably.
- **A long press** on a line starts a comment on it when the finger lifts. A
  drag before the lift extends the comment over the lines that the finger
  crosses, and the gutters of those lines are tinted. `DiffCollectionView`
  passes the press to the drag methods of `ReviewModel` that the Mac's gutter
  uses, so the same rules decide which lines a range can have. VoiceOver
  offers "Add Comment" as an action of each line.
- **The editor** opens in a sheet at its large size, so the keyboard doesn't
  cover the text. It has Write and Preview modes. Add puts the comment in the
  pending review and closes the sheet, and the pending comment then shows as a
  card. Cancel asks before it discards text.
- **Unfinished text** is saved as the user types. The text is still there
  after the sheet closes, and the line's badge shows a pencil until the comment
  is added or discarded.
- **A pending comment** has Edit and Delete buttons. Delete asks first.

The editor and the definition sheet never show together. Opening the editor
closes the definition sheet first.

The [whole-file page](#the-whole-file-page) shows the same badges and cards and
opens the same editor, because it reads the same `ReviewModel`. The page of a
rendered Markdown file shows formatted text in place of lines of code, so its
cards go in a sheet. A tap on a badge there opens the sheet, which has the
line's cards and an Add Comment button.

`UserModel` saves each signed-in user's pending reviews in a separate
directory, `users/<login>` in the app's Application Support directory, so two
users on one device don't share a review.

A comment is new when somebody else added it after the user's last visit to
the pull request's files. A new comment has a "New" badge in its card. When
the thread is collapsed, the badge is on the thread's line. The badge of the comment's
line and the comment count of its file each have a red dot. Once the diff has loaded, `UserModel` saves the time of the visit in
`UserDefaults`, in one dictionary for each signed-in user. On a first visit,
no comment is new. When the store loads a merged or closed pull request,
`UserModel` deletes the saved time of the visit to that pull request.

### Finishing a review

`FinishReviewSheet` in `DiffUI` submits the review. Both the Review button on
the pull request's page and the Review button above the diff open it. The
title of the button on the page shows the number of pending comments:
"Review · 2 pending", or "Review · 2" when the button is too narrow.

The sheet has a summary field and the three verdicts: Comment, Approve, and
Request Changes. On the user's own pull request, only Comment is enabled. Under the
verdicts, the sheet says how many pending comments the review sends. Two
lists follow, each with a Delete button for every comment, because these
comments aren't on a line of the diff:

- Replies to threads that are no longer on a line of the diff. The review
  sends them.
- Outdated drafts, whose lines are no longer in the diff. The review leaves
  them out. "Move to a Line…" closes the sheet, and opens the files when the
  sheet is on the pull request's page. A bar above the diff then says to touch
  and hold a line, and the next long press moves the draft to that line. The
  bar's Cancel button leaves the draft as it is. `ReviewModel` moves the draft,
  as on the Mac.

Submit sends the summary, the verdict, and the pending comments as one review.
The sheet is the confirmation step, so Submit sends the review without asking
again. `ReviewModel` decides when Submit is enabled, as on the Mac. While the
request runs, the sheet can't be closed. When GitHub accepts the review, the
sheet closes, the app removes the sent comments from the pending review, and
the store loads the pull request again. When GitHub refuses it, the sheet
stays open and shows GitHub's reason, and the summary and every pending
comment stay. Closing the sheet clears the reason. If someone pushes while the
sheet is open, the review goes to the new head commit, as
[diff-viewer.md](diff-viewer.md#review-comments) describes.

The review sends only the pending comments whose lines are in the diff, so the
sheet needs the diff loaded. On the pull request's page the sheet runs
`ChangedFiles.run()` itself, because `MainView` runs it only while the files
are on screen.

### Merging

`ReviewAndMerge` in `MobileShell` shows the Merge menu. `MergeChoices` in
`GitHubKit` decides what the menu offers and writes the confirmation's text,
for this menu and for the Mac's. [github.md](github.md#merging) describes
the rules.

- The menu lists the merge methods that the repository allows. When the
  viewer may bypass an unmet requirement, it offers "Merge Without
  Requirements" instead. It also offers "Enable Auto-Merge" or "Disable
  Auto-Merge" when GitHub allows them.
- When the menu would have exactly one choice, the app shows a button in its
  place. The button has that choice's title, such as "Squash and Merge".
  `MergeChoices.onlyChoice` returns that choice.
- A title that is too wide for its button shrinks. A title that is still too
  wide at the smallest size wraps to a second line, and both buttons then grow
  to the same height. On a folded phone, "Merge Without Requirements" wraps
  beside the Review button.
- The app disables an empty menu and hides its chevron.
- The app asks for confirmation before a merge. The confirmation opens under
  the Merge control and shows the pull request's number, its title, and the
  base branch. Auto-merge and Ready for Review skip the confirmation, because
  both can be undone.
- A stacked pull request merges with the open pull requests below it in its
  stack, all or nothing, and the confirmation lists every pull request that
  merges. Before the app asks for confirmation, it loads the stack with
  `GitHubStore.loadStack(of:)`, because the owner's open list may not have
  every member. The menu doesn't offer "Merge Without Requirements" or
  auto-merge for a stacked pull request. When a pull request below it is a
  draft, GitHub refuses the merge, and an alert shows GitHub's reason. See
  [Merging a stack](github.md#merging-a-stack).
- A draft shows a Ready for Review button in the menu's place when the viewer
  can push.
- The menu is disabled when all of its choices are unavailable. The
  [status line](#the-status-line) says what blocks the merge.
- After a merge the store loads each merged pull request and the owner's
  lists again.
  When GitHub refuses a merge, an alert shows GitHub's reason, and the app
  loads the merge state again.

### File contents

The diff that GitHub sends has the changed lines and a few lines around them.
The diff's hidden lines, the whole-file page, and a Markdown file's rendered
diff need the rest of the file. All three read it from one `SourceTree`:
`RemoteCommitTree` in `RepoKit`. `ChangedFiles` makes one for the diff's head
commit and gives it to `DiffModel` as `headTree`.

```mermaid
graph TD
    Hidden["Hidden lines<br/>DiffModel.loadContents(of:)"] --> Tree
    Whole["Whole file<br/>ChangedFiles.content(of:)"] --> Tree
    Rendered["Rendered Markdown<br/>DiffModel.setRendered"] --> Tree
    Tree["RemoteCommitTree.readFile"] -->|the archive has the file| Archive["DirectoryTree<br/>the unpacked archive"]
    Tree -->|no archive, or the archive lacks the file| Fetch["GitHubClient.fileText<br/>one file at the commit"]
```

- **Two sources.** On every read, the tree looks up the commit's files in
  `ArchiveCache`. [The archive](#the-archive) says when the app downloads
  them. Without them, the tree requests the file from GitHub with
  `GET /repos/{owner}/{repo}/contents/{path}?ref={commit}` and keeps its text
  in memory, so it requests each file once. It also requests a file that the
  archive lacks: GitHub leaves `export-ignore` paths out of an archive, and
  the app doesn't unpack symbolic links. `ChangedFiles` makes a new tree when
  the head commit changes.
- **Hidden lines.** The iOS app reads a file's hidden lines when the scroll
  settles near the file, because the app may have to request each file from
  GitHub. The Mac
  reads them for every file after the diff loads. A hunk's row then has a
  button that says how many lines are hidden, such as "Show 12 hidden lines". When more than 20 lines are hidden, the row
  also has two buttons. One shows the 20 lines after the previous hunk, and
  the other shows the 20 lines before the next hunk. `HunkHeader.expanders`
  lists the buttons for both platforms. When the read fails, the row shows
  only its heading. The app reads the file again when the scroll settles near
  other files, or when the archive finishes downloading.
- **A whole file.** Open File in the menu of a file's header pushes
  `FileContentView`, scrolled to the file's first change. The definition
  sheet's Open File button pushes it scrolled to the definition's line. In
  both cases the page marks the line that it scrolls to. See
  [The whole-file page](#the-whole-file-page). Open File is
  disabled in the menu for a deleted file and for a binary file. It's also
  disabled when GitHub didn't send a file's diff and the line counts are 0,
  because that file can be binary.
- **Rendered Markdown.** The Rendered item in the menu of a Markdown file's
  header pushes a page that shows `MarkdownDiffView`. As on the Mac, the page
  marks the changed blocks and draws Mermaid diagrams. The page hides the
  Mac's "+" button, because a comment on iOS starts with a long press on a
  line of the diff. A block has a badge for each of its commented lines, and
  a tap on a badge opens the sheet with that line's comments. On a touch
  screen, the page has narrower gutters than on the Mac. Each badge is inside
  its block and has a 44-point touch target.

### The whole-file page

`FileContentView` shows the file at the head commit. Deleted lines and the
comments on them appear only in the diff. If any thread or pending
comment is on a deleted line, a note at the top of the page shows the count,
such as "2 threads on deleted lines · Show in Diff". A tap on the note shows the
first of those threads in the diff. The page can also show a file that
the pull request doesn't change, without bars or badges.

`FileDiff.line(at:)` finds the diff's line for each line of the page. The
page uses the result to draw the gutter and to handle a long press:

| Line of the file | Gutter | Long press |
|------------------|--------|------------|
| Added or changed | Green bar | Starts a comment |
| Unchanged, in a hunk | No bar | Starts a comment |
| Outside every hunk | No bar | Shows "GitHub accepts comments only on lines in the diff." for 3 seconds |

- **Comments.** The cards and the badges work as in the diff. A comment from
  the page covers one line. A comment on a range
  of lines starts in the diff. While the user moves an outdated draft, the page
  shows the same bar as the diff, and a long press moves the draft.
- **Definitions.** A tap on an identifier opens the definition sheet, as in the
  diff. See [The sheet](#the-sheet).
- **A new head commit.** When a push changes the file's diff, the page reads
  the file again. The lines are disabled until the text and the diff are from
  the same commit.

`ChangedFiles.openedFiles` lists the open pages. Each page presents the next
one, and only the top page presents sheets.

```mermaid
flowchart LR
    diff["Diff"] -->|Open File| first["File page"]
    first -->|"Open File in the sheet"| second["File page"]
    second -->|Back| first
    first -->|Back| diff
    second -->|"Show in Diff"| diff
```

## Code navigation

A tap on an identifier in a diff or on the whole-file page opens a sheet that shows where the identifier
is defined. The sheet's References button lists the lines that use the name.
The searches are the Mac's: `DefinitionSearch` and `ReferenceSearch` search a
`SourceTree`, and a `DefinitionModel` stores the sheet's pages. See
[Go to definition](diff-viewer.md#go-to-definition).

The Mac's `SourceTree` is a commit in a clone, searched with `git grep`. An
iOS app can't run `git`, so the app searches one of two other trees:

| Tree | What it contains | When a lookup searches it |
|------|---------------|---------------------------|
| `DirectoryTree` in `RepoKit` | The repository's files at the head commit, unpacked from an archive | The cache has the head commit's archive |
| `MemoryTree` in `RepoKit` | The new version of each changed file | The cache doesn't have the archive |

`DirectoryTree.grep` finds the lines that `git grep -w -F -I` finds: whole
words, in text files, outside the vendored directories that the Mac's search
skips. It reads the commit's saved list of paths instead of walking the
directory, and searches groups of files at the same time. It joins the groups'
matches in path order, so it returns the same matches as a search of one file
after another.

Without the archive, a lookup reads each changed file through the diff's
`RemoteCommitTree`, which requests it from GitHub once. See
[File contents](#file-contents). For a file whose request fails, the
`MemoryTree` has only the lines that the diff shows, at their own line numbers. A
search of the `MemoryTree` can miss a definition, so the tree's `isPartial` is
true. The sheet then says that the search covered only the changed files, and
shows a Search Whole Repository button. The button downloads
the archive on any network and runs the search again. If the pull request gets
a new head commit during that download, the search waits for the new commit's
archive instead. If the new head commit comes later, the app downloads its
archive when the network allows it, or when the user taps the button again.

### The archive

`ChangedFiles` in `DiffUI` starts the download when a pull request's files
open, while the diff loads, and again when the pull request gets a new head
commit. For a small repository, it starts the download earlier, when the pull
request's page opens, so the archive is usually ready by the time the user
opens the files. A repository is small when GitHub reports its size as under
100 MB (`Repository.downloadsArchiveEarly`). The app uses the repository's
size because GitHub doesn't report an archive's size before sending the
archive. The repository's size includes the history, so the archive of one
commit is usually smaller.

In both cases, `ArchiveDownloadDecision` in `GitHubKit` decides whether to
download, from the network that `NWPathMonitor` reports and the setting:

| Network | Setting off | Setting on |
|---------|-------------|------------|
| Offline | Wait | Wait |
| Wi-Fi or Ethernet | Download | Download |
| Cellular or a personal hotspot, which iOS reports as expensive | Wait | Download |
| Low Data Mode, which iOS reports as constrained | Wait | Download |

The setting is "Download Repositories on Cellular", and it is off until the
user turns it on. It is in the account menu and on the signed-out screen, and
`UserDefaults` stores it under `ArchiveSettings.allowsCellularKey`.
`ChangedFiles` reads it when the network changes, when the head commit
changes, and when a lookup runs before the cache has the archive.

```mermaid
stateDiagram-v2
    [*] --> waiting: the network doesn't allow a download
    [*] --> inProgress: the network allows a download
    [*] --> ready: the cache has the commit
    waiting --> inProgress: the network changes, or Search Whole Repository
    inProgress --> ready: unpacked
    inProgress --> failed: the download or the unpacking fails
    failed --> inProgress: the network changes, or Search Whole Repository
```

`ArchiveStatus` is that state. After a new head commit, the status starts
again at one of the three first states. The sheet's note about a partial
search uses the status to say why the app doesn't have the archive.

### Download progress

The `inProgress` status has an `ArchiveProgress`, which is one of two steps:

| Step | What it counts | Label |
|------|----------------|-------|
| Downloading | Bytes received, and the archive's size when GitHub sends it | "Downloading 12 of 65 MB", or "Downloading 12 MB" without a size |
| Unpacking | Files unpacked, and the number of files in the archive | "Unpacking" |

```mermaid
flowchart LR
    client["GitHubClient.downloadArchive<br>bytes received"] --> cache["ArchiveCache<br>progress of each commit"]
    unpack["ArchiveCache.unpack<br>files unpacked"] --> cache
    cache -->|"read every 200 ms"| files["ChangedFiles.archive"]
    files --> bar["ArchiveProgressBar"]
    files --> sheet["DefinitionSheet"]
```

`ArchiveCache` stores the progress of each commit that it is downloading or
unpacking. `ChangedFiles` reads that progress every 200 ms while it waits for
the commit. `ChangedFiles` polls because the cache runs one download for all
the callers that ask for a commit, and each caller shows the same progress.

`ArchiveProgressBar` in `DiffUI` is a thin bar with the label above it. The
`archiveProgress(of:)` modifier stacks it above the diff, under the line with
the viewed count. On the whole-file page, the definition sheet
shows the progress instead.

| Status | What the bar shows |
|--------|--------------------|
| `inProgress` | The label and the bar. When GitHub doesn't send the archive's size, which is true of most archives, the bar stays empty during the download and a spinner shows beside the label. The bar fills while the files unpack. |
| `failed` | One line of text that says the repository didn't download, and no bar |
| `waiting`, `ready` | Nothing |

The definition sheet shows the same label and bar in its note about a partial
search, and while a search waits for the download.

### The cache

`GitHubClient.downloadArchive` requests `/repos/{owner}/{repo}/zipball/{commit}`
and saves the response to a file. `ArchiveCache` in `RepoKit` unpacks the file
with ZIPFoundation into the app's caches directory:

```
Library/Caches/Hermes/archives/<owner>/<name>/<commit>/
    files/    the commit's files
    paths     the files' paths, sorted
```

- **Seven days.** A commit expires 7 days after its last use. The app uses a
  commit when the user opens the files of a pull request with that head
  commit, and when a lookup or a file view reads the commit's archive. The
  cache stores the time of the last use as the modification date of the
  commit's directory, so that time is still available after a relaunch. `RootView` deletes the expired
  commits each time the app becomes active. The cache doesn't limit the number
  of commits or their total size, so the app downloads each commit in a stack
  once as the user moves through it.
- **One download for each commit.** Pull requests with the same head commit
  share a download. When a pull request gets a new head commit,
  `ChangedFiles` calls `cancelDownloads`, which stops the old commit's
  download unless another pull request needs that commit. A download continues
  when the user leaves the files, so the archive is ready when they return.
- **A whole commit or none.** The files unpack into `<commit>.partial`, which
  is renamed when the last file and the list of paths are written. A directory
  named for a commit always has every file. An unpack that fails or is
  cancelled deletes its `.partial` directory.
- **Entries stay inside the directory.** `archiveEntryDestination` drops the
  archive's top directory from each entry's path. It rejects an absolute path
  and a path with a `..` component. A rejected entry fails the whole unpack.
  The unpack skips symbolic links.
- **Other deletions.** The app deletes every archive when the signed-in user
  changes, because another user may not have access to the same repositories.
  iOS can delete the caches directory while the app isn't running.

### The sheet

`DefinitionSheet` in `DiffUI` is the sheet. The page on top presents it,
whether that's the diff or a whole-file page. The sheet opens at half height,
and the user can still tap the code above it to look up another identifier. It
closes when the user goes back.

- **The header** shows the name, and for a definition its kind and
  `path:line`. A Back button returns to the sheet's previous page.
- **A definition** shows the code from two lines above the defining line to
  60 lines below it, with the defining line marked.
- **Several definitions** show as a list to pick from.
- **A local variable or parameter** shows its declaration in the tapped file. When
  the user taps a deleted line, or the left half of a side-by-side diff, the
  code comes from the file's old version, and Open File is disabled.
- **References** show the lines that use the name, grouped by file. A tap on
  a line shows the code around it.
- **Show in Diff** closes the sheet and every whole-file page, scrolls the
  diff to the line, and marks the name. It expands the line's file when the file is collapsed. It is enabled when the diff shows the line, or holds the
  line back as part of a large file's diff, which the button then loads.
- **Open File** closes the sheet and pushes a page with the whole file, scrolled
  to the line. From a whole-file page, it pushes another page, so Back returns
  through the files to the diff.

While the sheet is open, the diff and the whole-file page draw a box around the
tapped identifier. If the sheet would cover the tapped line, they scroll the
line above the sheet. They also add room under their last row, so a line at the
end of a file can scroll above the sheet too.

The diff's `LineRowCell` and the page's `CodeLineRow` find the tapped identifier with `CodeLayout`, which lays a
line's code out with TextKit as the row draws it. The Mac's `NativeLineCell`
uses the same type for the pointer. A tap within 5 points of an identifier
counts as a tap on it. For VoiceOver, each line has a "Go to Definition of"
action for each of its identifiers.

## Search

The Search tab searches what the store has loaded for the selected owner: the
open pull requests, and the issues of each repository whose Issues list the
user has opened. When the user types words, the tab also
[searches GitHub](#search-on-github).
`SearchQuery` in `StateKit` reads the text, as it does for the Mac's command
palette, and `GitHubStore.search(_:in:ignoring:)` returns the loaded rows:

| Text | Rows |
|------|------|
| Words, such as `relay socket` | The pull requests and issues whose titles match, best match first. `fuzzyScore` ranks them. |
| `#123` | The loaded pull requests and issues with that number. |
| `repo#123` or `owner/repo#123` | The pull request or issue with that number in each repository that the name matches. For a number that isn't loaded, the row loads the item from GitHub and opens it. |
| A github.com or `hermes://` link | One row that opens the link's target. |

A tap on a pull request or an issue opens its page, as in the other tabs.

### Search on GitHub

The On GitHub section is below the loaded rows. It lists the first 20 pull
requests and issues that GitHub's search finds, in any state, and then up to 5
repositories. Show More loads the next 20.

```mermaid
sequenceDiagram
    actor User
    participant View as SearchView
    participant Model as GitHubSearchModel
    participant GitHub
    User->>View: types words
    View->>View: lists the loaded rows
    View->>Model: search(for:after: 500 ms)
    Note over Model: a change to the text cancels the search
    Model->>GitHub: pull requests, issues, and repositories
    GitHub-->>Model: first page
    View->>View: unlistedResults removes listed and ignored rows
    User->>View: taps Show More
    Model->>GitHub: pull requests and issues after the cursor
```

The search starts half a second after the user stops typing, or at once when
they press the Search key on the keyboard. After a search fails, pressing the
key again repeats the search.

`gitHubSearchText(for:in:)` in `StateKit` adds `user:<owner>` to the text, so the
search covers the selected owner. GitHub accepts `user:` for an organization
too. When the text already has a `repo:`, `org:`, `user:`, or `owner:` qualifier,
the function returns the text unchanged. GitHub's other qualifiers, such as
`is:merged`, work in both cases.

A row shows only its state, title, repository, number, author, and age. It
leaves out checks and review status, because GitHub spends about 100 ms on them
for each pull request.

A tap on a row opens the `hermes://` link of its item or repository. See
[Links](#links). A long press opens a menu with Share…, Copy Link, and Open on
GitHub, as on a loaded row.

The results are in `GitHubSearchModel` instead of `GitHubStore`,
because only the Search tab shows them and the next search replaces them.

## Links

The app opens `hermes://` links: its Info.plist registers the scheme.
[deep-links.md](deep-links.md) lists the links. `RootView` receives a link in
`onOpenURL` and passes it to `MainView`. A link that arrives while nobody is
signed in waits until a user signs in. `MainView` also handles a link that the
user taps in a comment, because it sets the `openURL` action.

`LinkRoute` in `MobileShell` decides what a link does:

| Link | What the app does |
|------|-------------------|
| A pull request or an issue | Shows the item's page in the current tab, or in the Inbox when the Repositories tab is showing its list of repositories. When the link points to a comment on the conversation, the app doesn't scroll to the comment. GitHub accepts an issue's number in a pull request link, and a pull request's number in an issue link. So for a number that isn't in the store, the app fetches the item from GitHub to find out whether it's a pull request or an issue. |
| A pull request's `/files` or `/changes` page, a file or a line on it, or a review comment | Opens the pull request's changed files and scrolls to the file or the line. When the diff doesn't have the line, the app scrolls to the file. For a review comment, it scrolls to the thread's card, and expands the thread if it's collapsed. The files open in the tab that would show the pull request's page. |
| Any other github.com link to the pull request or issue on screen | Opens in the browser, because it points to something that the app can't scroll to, such as a comment on the conversation or a commit. |
| A stack | Shows [the stack page](#the-stack-page). Back returns to the page of the stack's bottom pull request. |
| `hermes://owner/repo` | Shows the repository's pull requests in the Repositories tab. The tab lists the selected owner's repositories, so a link to any other repository opens in the browser. If the repository isn't in the lists yet, the app follows the link after the lists finish loading. |
| A github.com repository page, or any other web page | Opens in the browser. The app can't tell a repository from a page such as `/settings/tokens`, because both paths have two parts. |
| `hermes://relay.join` | Asks whether to join [the relay](#relays). |
| Any other `hermes://` link | Shows an alert. |

### The share extension

"Open in Hermes" is a share extension, `HermesShare`, with the bundle ID
`com.coderinserepeat.hermes.share`. The share sheet offers it when the
user shares exactly one web link, and shows it in the row of apps under the
name Hermes.

```mermaid
sequenceDiagram
    actor U as User
    participant S as Share sheet
    participant E as HermesShare
    participant A as Hermes
    U->>S: shares a github.com link
    S->>E: the link
    E->>E: DeepLink.appURL(forGitHub:) makes a hermes:// link
    E->>A: opens the hermes:// link
    A->>A: LinkRoute shows the page
```

`Mobile/ShareExtension` contains the extension's one view controller. The
extension links the package's `HermesLinks` product, which is `GitHubKit`
alone, for `DeepLink.appURL(forGitHub:)`. It shows an alert when the link
isn't a pull request, issue, stack, or repository on github.com, and when it
can't open the app. It reads only the shared link, so it runs without an App
Group or Keychain access.

The extension's `openInHermes(_:)` first calls `NSExtensionContext.open(_:)`.
Apple's documentation says that each kind of extension decides whether to
allow the call. For iOS, the documentation lists only Today widgets and
iMessage apps as supporting the call. When the call returns false,
`openInHermes(_:)` walks up the responder chain to the `UIApplication` that
hosts the extension and calls `open(_:)` on it. Apple doesn't document opening
an app through the responder chain, so check that it still works on each new
version of iOS.

iOS presents every share extension in a sheet, and this extension has nothing
to show in it. The view controller sets the sheet's height to zero when its
view loads, and reads the link in `viewIsAppearing`, before the sheet finishes
appearing. iOS can show the sheet before it has started the extension. A blank
sheet then stays on the screen until the view loads. The alert needs the sheet,
so the view controller restores the sheet's height before it shows the alert.

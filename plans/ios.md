# iOS

Hermes for iPhone and iPad shares this package with the Mac app. The app signs
in to GitHub, lists the signed-in user's open pull requests, and shows a pull
request's overview: its state, description, timeline, and checks. It opens
`hermes://` links, and its share extension opens github.com links. It doesn't
show a diff yet.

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
        MobileShell --> MarkdownUI
        MobileShell --> HermesUI
        MobileShell --> StateKit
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
| `GitHubKit` | Everything except the code that runs `gh`: reading the token, forwarding webhooks, and merging a whole stack. |
| `RepoKit` | The `SourceTree` protocol and the types it uses. The rest runs `git`. |
| `HermesUI` | Everything except the code built on AppKit. |
| `MarkdownUI` | `MarkdownView`, the web view that hosts the bundled page, and the page itself. The image viewer and the Markdown diff are Mac-only. |
| `DiffUI` | The models. The views are Mac-only, and so are the working-tree and local-branch sources. |
| `ChecksUI` | The check list's model, the views that draw one check, the log parser, and `ChecksList`, which builds only for iOS. The Mac's check list and the log viewer are Mac-only. The check detail model is Mac-only too, because it stores the log viewer's model. |
| `AccountsUI` | Everything. Its model also compiles on macOS, where the tests run. Its views are iOS-only. |
| `MobileShell` | Everything. On macOS only `LinkRoute` compiles, because it has tests. |

On iOS, shared code works differently in these places:

- **`GitHubClient` requests its token from the `TokenStore`.** The initializer
  without a `token` argument reads the token from `gh`, so it exists on macOS
  only. The iOS app uses `init(login:tokens:)`. See [Tokens](#tokens).
- **`MarkdownView` opens an image's URL and ignores links to anchors.** A tap
  on an image opens the image's URL through `openURL`, because the image
  viewer is an AppKit window. A tap on a link to an anchor in the same comment
  doesn't scroll to the anchor, because the screen scrolls the page and the
  web view doesn't.
- **`DiffModel` reads only the diff from GitHub.** `RepoCache` is an empty
  type on iOS, because an iOS app can't run `git`. With an empty `RepoCache`,
  the model can't read files at the head commit, so hidden context, rendered
  Markdown, and definition lookups are unavailable on iOS. A diff that GitHub
  rejects as too large fails to load.

## Keeping Mac code out of the iOS build

Mac-only code goes inside `#if os(macOS)`. That covers views built on AppKit,
and code that starts a process, because iOS can't run `gh` or `git`.

- A file that is Mac-only throughout starts with `#if os(macOS)` and ends
  with `#endif`.
- A file with both shared and Mac-only code wraps only its Mac-only
  declarations in `#if os(macOS)`.
- Shared code that needs a platform type uses a small type alias.
  `PlatformImage` in `HermesUI` is `NSImage` or `UIImage`, and the diff's line
  colors use a private alias for `NSColor` or `UIColor`. Add an alias only
  when code on both platforms needs the type.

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
- **`Mobile/`** contains the Xcode app target, `HermesMobile`. `Mobile/App` has
  the asset catalog with the app icon, the privacy manifest, and the `@main`
  type, which shows `RootView`. Keep code out of it: `make ios-check` and
  the tests don't cover it.

Each feature's views and model go in a `*UI` target, as on the Mac.
`AccountsUI` is the first one made for iOS. The tabs and lists are in
`MobileShell`, as the Mac's lists are in `Hermes`. See [Lists](#lists).

An iOS app needs an Xcode project.
[XcodeGen](https://github.com/yonaskolb/XcodeGen) writes
`Mobile/HermesMobile.xcodeproj` from `Mobile/project.yml`, and git ignores the
result. `project.yml` sets the bundle IDs, the Info.plist keys, and the team.
It declares two targets. The app links the `HermesShared` product of the
package in the parent directory and contains the share extension. The
extension links the package's `HermesLinks` product. See
[The share extension](#the-share-extension). `mise.toml` pins XcodeGen.

The app has the same bundle ID as the Mac app, `com.coderinserepeat.hermes`.
The app doesn't use an iOS capability, so it doesn't need an entitlements file.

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
| `HERMES_SCREEN=sign-in` | Starts a sign-in at launch, so the screen shows a code from GitHub. |
| `HERMES_SCREEN=repositories` | Starts on the Repositories tab. |
| `HERMES_SCREEN=pull-request` | Opens the first pull request in the Inbox. |
| `HERMES_SCREEN=timeline` | Opens the first pull request in the Inbox, scrolled to the end of its timeline. |
| `HERMES_SCREEN=checks` | Opens the checks of the first pull request in the Inbox. |

The invented pull requests each have a description, comments, review threads,
commits, and checks.

To load the lists with the token that `gh` has, without printing the token:

```sh
SIMCTL_CHILD_HERMES_TOKEN="$(gh auth token)" xcrun simctl launch booted com.coderinserepeat.hermes
```

A build launched this way sends only read requests to GitHub, like a build
after a normal sign-in.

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
provisioning profile that it needs. `Mobile/ExportOptions.plist` configures the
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

### Tokens

The OAuth App issues tokens that expire. An access token lasts about eight
hours. A refresh token lasts six months and works once: a refresh returns a new
pair, and the old pair stops working.

`TokenStore`, an actor in `GitHubKit`, stores the sign-ins. A `SignIn` is a
user's login, name, and avatar URL with their token pair and both expiry
times. `KeychainStorage` stores each sign-in as one Keychain item: a generic
password under the service `com.coderinserepeat.hermes.github`, with the login
as its account. The items stay on the device, because a refresh token works
once and two devices can't share it.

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
    NeedsRefresh --> NeedsRefresh: the refresh request fails
    NeedsRefresh --> SignedOut: GitHub rejects the refresh token
    NeedsRefresh --> SignedOut: the refresh token has expired
    Usable --> SignedOut: the user signs out
    SignedOut --> [*]
```

- **Usable.** The store returns the stored access token.
- **Needs refresh.** The store exchanges the refresh token for a new pair, saves
  the pair to the Keychain, and then returns the new access token. Callers
  that arrive during a refresh wait for its result, so each user has one
  refresh running at most. GitHub refreshes a token from device sign-in
  without a client secret.
- **Signed out.** GitHub returned an OAuth error for the refresh, or the
  refresh token's expiry time passed. The store deletes the Keychain item,
  reports the login on its `signOuts` stream, and throws
  `GitHubError.signedOut`.

GitHub rejects an access token with HTTP 401 when the user revokes Hermes in
GitHub's settings. The request fails, and the client has the store refresh
that user's tokens. GitHub rejects the refresh token of a revoked sign-in too,
so the store signs the user out.

When a refresh request fails, the store keeps the sign-in and throws the
network error. If GitHub accepted the refresh token but its response was lost,
GitHub rejects the next refresh, and the user has to sign in again.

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
- **Somebody is signed in.** An avatar button in the Inbox's navigation bar
  opens the account menu. The menu has a picker for the owner whose lists show.
  It also switches between users, adds a user, and signs the current user out. After a sign-out, the app shows the next signed-in user,
  or the signed-out screen when nobody else is signed in. A sign-out deletes
  the tokens from the device and leaves them valid on GitHub until they
  expire, because revoking a token needs the client secret.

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
| Inbox | The owner's open pull requests under one Inbox filter. The user picks the filter from a row of chips, and each chip shows its filter's count. Needs You, the attention list, is selected at launch. |
| Repositories | The owner's repositories that have an open pull request. A tap on a repository lists its pull requests. |
| Search | A placeholder. |

### Owners

The lists show one owner at a time: the signed-in user, or one of the user's
organizations. The Mac shows one account per window in the same way. When the
user belongs to an organization, the account menu has a picker of owners, and
`ViewerProfile.accounts` in `GitHubKit` supplies its rows. The Inbox and
Repositories screens show the owner's login as a subtitle under the title.

`UserModel` stores the selected owner's login in `UserDefaults`, under a key
for each user. At launch the app shows the saved owner, or the user's own
account if the user has left that organization. Picking another owner closes
the pull request that each tab has open and returns each tab to its first
screen.

### The store

`AppModel` creates a `UserModel` for the current user, and a new one when the
current user changes. A `UserModel` owns that user's `GitHubStore`, and every
list reads its rows from the store, as on the Mac. The store reloads its
`watched` pull requests by ID on each refresh. On iOS, these are the pull
request that each tab has open and the selected owner's attention list.

The store's cache works as [store.md](store.md#cache-between-launches)
describes. A `UserModel` restores the cache in its initializer, and `RootView`
saves the cache when the app goes to the background. `AppModel` deletes the cache
when the user signs out or the app shows another user.

### Rows

The lists come from the code that builds the Mac's lists:

- `InboxFilter.list` in `StateKit` returns a filter's rows, grouped into
  stacks, with each row's attention reason.
- `repositorySections` in `StateKit` returns the repositories and each one's
  pull requests.
- `PullRequestRow` and `StackRow` in `HermesUI` draw the rows. On iOS a title
  wraps to two lines, and the attention reason's badge is colored by reason.

The iOS lists differ from the Mac's:

- They hide a bot's pull request outside the Bots filter, unless it has a
  failed check or conflicts. The app has no setting that shows every bot's
  pull requests.
- They list repositories that the Mac ignores, because the Mac keeps its
  ignore list in its own settings.
- A stack always shows its pull requests.

### Keeping the lists fresh

The store polls GitHub for the selected owner's lists while the tabs are on
screen,
because `MainView` applies `.showing(.account(owner), in: store)`. The owner's
lists reload when the user pulls a list down, or taps the Try Again button
that shows when the first load fails. When the app comes to the front, the
store reloads the lists if they are stale. If a reload fails, a row above the pull requests shows the
error, and the pull requests from the last load stay listed.

### Opening a pull request

A tap on a row opens the pull request. `UserModel` stores the open pull request
of each tab, and the screen's width decides where `MainView` shows it:

```mermaid
graph LR
    subgraph narrow["Compact width: folded phone"]
        L1[Tab's list] -->|push| P1[Pull request]
    end
    subgraph wide["Regular width: unfolded phone, iPad"]
        L2["Tabs in a 320 pt pane"] --- P2["Pull request fills the rest"]
    end
```

- **Compact width.** The tab's navigation stack pushes the pull request above
  the list that was tapped. Each list of pull requests declares the push with
  `.pushing(_:in:)`.
- **Regular width.** The tabs sit in a pane `Theme.listPaneWidth` wide, with
  the tab bar under the list, and the open pull request fills the rest of the
  screen. The open pull request's row is highlighted. The pane's rows leave
  out the line counts.

## The pull request page

`PullRequestPage` in `MobileShell` is one scrolling page. It reads the pull
request, its detail, and its checks from the store.

```mermaid
graph TD
    Page["PullRequestPage<br/>title, author, badges"] --> Rows
    subgraph Rows["Rows"]
        Files["Files changed"]
        Checks["Checks"]
        Stack["Stack, for a stacked pull request"]
    end
    Page --> Timeline["PullRequestTimeline<br/>description, review requests, activity, commits"]
    Files -->|push| FilesChangedPage["FilesChangedPage (placeholder)"]
    Checks -->|push| ChecksList["ChecksList in ChecksUI"]
    Stack -->|push| StackPage["StackPage (placeholder)"]
```

- **The header** shows the title and number, the repository, the author, and
  when the pull request last changed. Under them, `PullRequestBadges` in
  `HermesUI` draws the badges that the Mac's header draws: the state, the
  branches, the review decision, and whether the pull request can merge. A
  badge for the checks follows. `FlowLayout` moves the badges that don't fit
  onto a new row.
- **The rows** each show a summary and push a page. Files changed shows how
  many files the user has marked as viewed and the line counts. Checks shows
  how many checks passed, failed, or are still running. Stack shows the pull
  request's position in its stack, and only a stacked pull request has it.
  `PullRequestRoute` lists the three pages. `FilesChangedPage` and `StackPage`
  are placeholders.
- **The timeline** is `PullRequestTimeline`. It shows, in the order of the
  Mac's Conversation tab, the description, the requested reviewers, the
  activity, and the commits. `activity(of:)` in `GitHubKit` returns the
  activity, which is the comments, the reviews, and the review threads, sorted
  by date. A thread is sorted by the date of its first comment, and a resolved
  thread starts collapsed. The timeline is read-only.
- **The Open on GitHub button** opens the pull request in the browser. It is
  in the navigation bar on a narrow screen. Beside the lists the page hides
  the navigation bar, and the button is next to the title.

The store polls GitHub for the pull request while the page is on screen,
because the page applies `.showing(.pullRequest(key), in: store)`. A pull down reloads the pull
request, its detail, and its checks. When the detail fails to load, the
timeline shows the error with a Try Again button.

### Markdown

`MarkdownView` in `MarkdownUI` draws a description or a comment. It hosts the
bundled page in a `WKWebView`, as on the Mac. The web view is as tall as the
Markdown, so the screen scrolls and the web view doesn't. A link opens
through SwiftUI's `openURL` action, which `MainView` sets. See [Links](#links).

### Checks

`ChecksList` in `ChecksUI` lists the checks of the head commit, grouped by
workflow, with each check's state and duration. `CheckList.grouped` groups
them, as on the Mac. A tap on a check opens its page on github.com. The list
polls while it is on screen, and a pull down reloads it. `ChecksCount` draws
the Checks row's summary.

## Links

The app opens `hermes://` links: its Info.plist registers the scheme.
[deep-links.md](deep-links.md) lists the links. `RootView` receives a link in
`onOpenURL` and passes it to `MainView`. A link that arrives while nobody is
signed in waits until a user signs in. `MainView` also handles a link that the
user taps in a comment, because it sets the `openURL` action.

`LinkRoute` in `MobileShell` decides what a link does:

| Link | What the app does |
|------|-------------------|
| A pull request or an issue | Shows the pull request's page in the current tab, or in the Inbox when the current tab isn't showing a list of pull requests. The app ignores the link's comment, file, or line. GitHub accepts an issue's number in a pull request link, and a pull request's number in an issue link. So for a number that isn't in the store, the app fetches the item from GitHub, and opens an issue in the browser. |
| A github.com link to the pull request on screen | Opens in the browser, because it points to something the page doesn't show, such as a comment or a commit. |
| A stack | Shows the stack's bottom pull request. |
| `hermes://owner/repo` | Shows the repository's pull requests in the Repositories tab. The tab lists the selected owner's repositories, so a link to any other repository opens in the browser. The app follows the link after the lists have loaded. |
| A github.com repository page, or any other web page | Opens in the browser. The app can't tell a repository from a page such as `/settings/tokens`, because both paths have two parts. |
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

iOS has no supported way for a share extension to open its app.
`NSExtensionContext.open(_:)` returns false in a share extension. The
extension's `openInHermes(_:)` instead walks up the responder chain to the
`UIApplication` that hosts the extension and calls `open(_:)` on it. Apple
doesn't document this, so check that it still works on each new version of
iOS.

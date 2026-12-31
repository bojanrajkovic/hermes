# The GitHub store

Hermes keeps one copy of everything it knows about GitHub, in `GitHubStore`
(the `StateKit` target). The sidebar, the lists, and every screen read from it,
so two views of the same fact can't disagree. A count is a field on a record,
and every view reads that field.

When a view shows something wrong, fix the store's copy. Don't give the view
a second source, and don't copy a value from one place into another.

## Shape

`AppStore` owns one `GitHubStore` for the app. Records live in tables keyed by
identity. An account's lists hold keys into those tables, so a pull request
that two lists show is one record.

```mermaid
graph TD
    AS[AppStore] --> GS[GitHubStore]
    GS --> PR["pullRequests [ItemKey: PullRequest]"]
    GS --> IS["issues [ItemKey: Issue]"]
    GS --> RE["repositories [RepositoryRef: Stamped&lt;Repository&gt;]"]
    GS --> AC["accounts [login: AccountLists]"]
    GS --> IL["issueLists [RepositoryRef: IssueList]"]
    AC -. keys .-> PR
    AC -. refs .-> RE
    IL -. keys .-> IS
```

| Table or list | Holds | Written by |
|---|---|---|
| `pullRequests` | Every pull request Hermes has loaded, open or not. | List refreshes, loads by number, webhook payloads. |
| `issues` | Every issue Hermes has loaded. | Issue pages, loads by number. |
| `repositories` | Each repository's URL, visibility, and open issue count. | The account's repository load and every issue page. |
| `accounts[login]` | The account's open pull requests and repositories, as keys, plus its review signals and load state. | The account's refresh. |
| `issueLists[repo]` | The loaded part of a repository's open issues, as keys, and its cursor. | Issue pages. |
| `details[key]` | A pull request's commits, and its description, conversation, reviews, and review threads with their reactions. The conversation tab and the diff's review threads read it. | The pull request's poll, webhook changes, a submitted review, a sent comment, and the user's reactions. |
| `readiness[key]` | Whether a pull request can merge, how, and which checks merging requires. | The pull request's poll, when its head, update time, or checks change, and after Hermes merges it, turns its auto-merge on or off, or marks it ready for review. |
| `revisions[key]` | A pull request's head commit, update time, and viewed files. | The pull request's poll, the diff's own load, and viewed marks. |
| `checks[commit]` | A commit's checks, keyed by repository and commit SHA, so a pull request's checks are its head commit's. The checks tab and the conversation's summary read the same list. | The commit's poll, webhook changes, retries, and reruns. |
| `issueDetails[key]` | An issue's description and first 100 comments, with their reactions. The comment count is in the issue's record, which the detail load also writes, so the row and the detail show the same number. | The issue view, when it opens and when the issue's update time moves. A sent comment, which also raises the count. The user's reactions. |
| `stacks[stackID]` | The members of a stack as GitHub lists them, bottom first, merged and closed ones included. The merge confirmation and the iOS stack page read it. | The Merge menu, before it asks for confirmation. The stack page, when it opens and when the user pulls it down. |
| `viewer` | The signed-in user's login. | Sign-in. |

Records stay until the app quits. A screen that shows one again makes the
store load it again, so a kept record doesn't stay stale on screen.

## Cache between launches

The store saves its tables to `~/Library/Caches/Hermes/store.json` and
restores them at the next launch, before any window opens. The lists show
at once instead of after the first refresh. The file is a cache, not a
second home for GitHub state: the store reads it once, and every fetch
after that writes over what it restored.

```mermaid
sequenceDiagram
    participant D as AppDelegate
    participant S as GitHubStore
    participant F as store.json
    D->>S: restore(from:) in applicationWillFinishLaunching
    S->>F: read and decode
    F-->>S: snapshot, or nothing
    Note over S: windows open and poll
    loop every 2 minutes
        D->>S: snapshot()
        D->>F: encode and write, off the main actor
    end
    D->>F: snapshot().write(to:) in applicationWillTerminate
```

The iPhone and iPad app keeps the same file in its own caches directory, and
reads the file when it creates the signed-in user's store. The app saves the
file each time it goes to the background. That save replaces the Mac's timer
and its save at quit, because iOS can end a background app without notifying
it. The app deletes the file when the user signs out or when it shows another
user.

What it keeps:

| Kept | Left out |
|---|---|
| The pull requests in an account's open list, and their `details`, `readiness`, and `revisions`. | Pull requests that are in no list, such as one opened by link. |
| `repositories`, with each record's fetch time. The sidebar's issue counts live here. | `issues`, `issueLists`, `issueDetails`, and `stacks`. |
| `accounts`: the open list, repositories, review signals, `hasLoaded`, and `pullRequestsLoadedAt`. | `detailErrors`, `issueDetailErrors`, and the errors in `AccountLists` and `CommitChecks`. |
| The loaded checks of each kept pull request's head commit. | Load state: `isRefreshing`, `lastAttempt`, `repositoriesTriedAt`, `lastRefresh`. |
| | The bookkeeping that orders loads: write counters, load counters, `AppliedPayloads`, and what each detail was loaded for. |

Keeping only what the account lists name stops the file from growing across
launches. Issue lists stay out for the same reason: every refresh reloads
each issue list the store holds, at one request per 100 loaded issues, so
carrying them across launches would grow that cost without end. A
repository's Issues list loads its first page when opened, and ⌘K finds
issues once a list has loaded.

**A restored value never beats a fetched one.** Restoring merges into the
tables and keeps any record a fetch already wrote. After that, every fetch
writes over a restored record: plain tables take any write, and a `Stamped`
value keeps the start time of the fetch that produced it, which is before
any fetch this launch makes. The bookkeeping starts empty, so each screen's
first poll loads its detail, readiness, and checks, and no write counter or
payload makes a load drop its answer.

**The first refresh loads only what changed.** `pullRequestsLoadedAt` is
restored, so the account's first refresh searches for pull requests updated
since the last launch's load. That finds pull requests that closed while
Hermes was quit, and costs a few requests instead of a full load.

**An account that loaded over a day ago isn't restored.** GitHub's search
returns at most 1,000 results. After a longer gap, a busy organization could
have more closed pull requests than that, and the ones the search missed
would stay listed. The check reads each account's own `pullRequestsLoadedAt`,
not the file's save time, because an account no window has shown keeps its
old load time through every save. Leaving it out also drops it from the next
save, so the file doesn't collect accounts nobody opens.

**Another user's snapshot is dropped at sign-in.** The snapshot records the
signed-in user. When `gh` now signs in as someone else, `signedIn(as:)`
empties the restored tables, so the last user's private pull requests don't
show.

**A file that doesn't decode is deleted**, such as one an older build wrote.
There is no migration: the next launch loads from GitHub.

**Encoding.** GitHubKit's models decode GitHub's GraphQL shapes with
hand-written `init(from:)`. Their `encode(to:)` writes the same shape back,
so each model has one decoder for both GitHub and the cache, and a
round-trip test catches a decoder and encoder that drift apart. A separate
cache format would have needed a second decoder per model, because a type
has only one `Decodable` conformance. Two values have no GraphQL shape:
`ChecksRollup.optionalFailed` and `.missing`, which Hermes works out itself. `PullRequest`
writes its rollup under an extra `checkState` key, which the decoder reads
when it is present.

Snapshot mode (`HERMES_SNAPSHOT_DIR`) doesn't create the app delegate, so it
neither reads nor writes the cache.

## The ignore list

`IgnoreList` in `StateKit` stores the repositories that the user ignores, for
both apps. It isn't GitHub state, so it's separate from `GitHubStore`. `GitHubStore`
still loads ignored repositories, and each app filters them out of what
it shows. A repository matches an entry when their owners and names are the
same without regard to case, which is how `RepositoryRef` compares.

The list is saved in the app's `UserDefaults` and copied to iCloud's key-value
store, both under the key `ignoredRepositories`. The Mac app and the iOS app
have the same bundle ID and team, so they share one iCloud store.

```mermaid
flowchart TD
    launch[Launch] --> has{Does iCloud have a list?}
    has -->|"Yes, even an empty one"| take[Replace the local list]
    has -->|"No, and the local list has entries"| upload[Copy the local list to iCloud]
    edit[The user changes the list] --> save[Save it locally]
    save --> upload
    other[Another device changes the list] --> take
```

- **The last write wins.** Each change writes the whole list. If the user
  edits it on two devices while one is offline, one of the edits is lost. Hermes
  doesn't merge edits, because the user rarely edits the list and a merge would
  need a key for each repository and a record of each removal.
- **Without iCloud, the local list still works.** In a build without the
  iCloud entitlement, `NSUbiquitousKeyValueStore` returns nil and discards writes. When
  iCloud has no list, for example after the user signs out of iCloud, the app
  keeps the local list.
- **Only signed release builds sync on the Mac.** Local builds don't have the
  entitlement. See [build-system.md](build-system.md#icloud-and-the-provisioning-profile).

`HERMES_SHOW_IGNORED=1` makes `IgnoreList.inForce` empty for one run, and the
saved list doesn't change.

## Which answer wins

Two fetches can return the same fact in either order. The one that started
later saw GitHub later, so its answer wins even when it arrives first.
`Stamped` holds a value with its fetch's start time and refuses a write from a
fetch that started earlier.

For example, the repository list loads every 10 minutes, and each issue page
also reports the open issue count. Both write the repository record. If the
repository load started first but answered last, its older count is dropped.
A viewed mark writes the pull request's revision with the time of the click,
so a poll that asked GitHub before the click can't undo the mark. Until GitHub
confirms the mark, every revision the store takes keeps it.

A pull request's detail uses a counter instead: a webhook change applied while
a load runs makes the load ask again, and a load that a later one overtakes
drops its answer.

A comment sent from Hermes joins the loaded conversation when GitHub answers.
A webhook or a reload may have brought it already, so it is added only when
no comment with its ID is there.

`toggleReaction(_:on:in:)` adds or removes the user's reaction to a
description, comment, or review. The store shows the change at once, before
GitHub answers:

```mermaid
sequenceDiagram
    participant V as Chip or menu
    participant S as GitHubStore
    participant G as GitHub
    V->>S: toggleReaction
    S->>S: show the change in the loaded detail
    S->>G: addReaction or removeReaction, after the subject's earlier changes
    alt GitHub accepts
        G-->>S: the subject's reactions
    else GitHub refuses
        G-->>S: error
        S-->>V: throws
    end
    S->>S: when no change is waiting, show the reactions that GitHub last confirmed
```

For each description, comment, or review, the store sends one change at a
time. If the user taps a chip twice quickly, the store sends the add, waits for
GitHub's answer, and then sends the remove. It shows an answer only when no
later change is waiting, so the first answer can't undo the second tap. Each
reaction also raises the detail's counter, `detailWrites`, so a detail load
that was already running runs again.

Webhook payloads use `AppliedPayloads`. A payload older than the last one a
pull request took is dropped, and a load that ran while a payload arrived
loads that pull request once more. [webhooks.md](webhooks.md) has the details.

## Webhooks

`WebhookUpdates` in `StateKit` puts each webhook or relay delivery into the store: a pull
request's fields into its record, a comment or review into its detail, a
thread change into its threads, a check into its commit's checks. What a
payload can't carry loads, but only while a screen shows it (`isShowing`).
Screens see the change because they read the store. A delivery that arrives
while a tab is closed and can be applied shows when it opens. One that can't
be applied is caught by the tab's first poll when it opens. [webhooks.md](webhooks.md) has the table of
deliveries.

## Polling

Screens say what they show with the `.showing(_:in:)` view modifier from
`HermesUI`. It registers an `Interest` while the view is on screen and
releases it when the view goes away, through `.task` cancellation. The store
runs one poll loop per interest while any screen shows it, so two windows on
one account cost one refresh.

```swift
// Each window keeps its account's lists fresh while it is open.
RootView()
    .showing(.account(model.login), in: model.github)
```

| Interest | Refreshes | How often |
|---|---|---|
| `.account(login)` | The account's open pull requests, its repositories (every 10 minutes), and its opened issue lists. | Every 15 seconds while Hermes is the active app. In the background, every `refreshInterval` from Settings (60 seconds by default). |
| `.checks(commit)` | The commit's checks. The first refresh runs when a screen starts showing them. Refreshes continue while a check is queued or running, a workflow run waits for approval, or an open pull request's required check is missing, and for 2 minutes while the list is empty. A failed refresh tries again after 10 seconds, or once a used-up rate limit resets. A failed first load waits for Retry. | Every 10 seconds. |
| `.pullRequest(key)` | The pull request's revision. When the head or update time moved, its record and detail. When the head, update time, or checks moved, its merge readiness. | Every 10 seconds. The pull request pane shows it, so every tab gets it. |

A loop polls as soon as a screen shows its interest, then once per interval.
An account's loop asks `shouldRefresh` whether a tick loads, so in the
background it waits for `refreshInterval`. ⌘R refreshes at once. When Hermes
becomes the active app, it refreshes at once too, unless a refresh succeeded
in the last 10 seconds.

A poll runs in its own task. When the last screen goes away the loop stops,
and a poll already running finishes.

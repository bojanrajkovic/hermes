# GitHub

`GitHubKit` talks to github.com. It holds the API client, authentication, the
domain models, and the bot filter. It also holds the relay client, described in
[relay-client.md](relay-client.md), and the webhook forwarder, described in
[webhooks.md](webhooks.md). It has no UI and no dependencies.

## Authentication

The Mac app stores no credentials. `GitHubAuth.token()` runs `gh auth token` and
returns what it prints. An iOS app can't run `gh`, so `GitHubKit` also has
GitHub's device sign-in and a Keychain store for its tokens.
[ios.md](ios.md#sign-in) describes them.

A macOS app starts with a minimal `PATH`, so `gh` is looked up in
`/opt/homebrew/bin` and `/usr/local/bin` first. If it is in neither, Hermes
asks the user's login shell with `command -v gh`.

Two failures have their own startup screen:

- `ghNotInstalled`: no `gh` binary was found.
- `ghNotLoggedIn`: `gh auth token` failed or printed nothing.

## The client

`GitHubClient` is an actor. The app creates one at launch and passes it to
every model that needs it.

- The token is read on first use and kept. When GitHub answers HTTP 401, the
  client drops it, and the next call reads it again. A client made for a
  `TokenStore` requests the token from the store before every request instead,
  because the store replaces a token that is about to expire.
- `get`, `post`, and `put` send REST requests. `graphQL` runs a query or a
  mutation.
- REST requests ignore the URL cache. GitHub marks responses cacheable for 60
  seconds, which would hide a change from a caller that polls.

When GitHub responds with HTTP 403 or 429 for a used-up rate limit, and the
limit resets within 5 minutes, the client pauses. Every request, read or
write, waits for the reset, because GitHub asks clients to wait until then.
The client reads the reset time from `retry-after`, or from
`x-ratelimit-reset` when `retry-after` is missing. When GitHub sends neither
header, the client waits a minute. GraphQL reports a used-up limit with HTTP
200 and a `RATE_LIMITED` error. The client throws `GitHubError.rateLimited`
for it but doesn't pause.

`retryingReads` runs a read up to two more times. It retries on HTTP 502 or
504, which is how a GraphQL query that ran too long fails. It also retries a
read that hit a rate limit resetting within 60 seconds, once the reset passes. The searches,
the pull request fields, the repository list, and a pull request's file list go
through it. Other reads,
such as a pull request's detail, revision, and checks, fail on the first error,
and their next poll tries again. A mutation never retries: it may have been
applied before the gateway gave up.

Every method throws `GitHubError`. `describe(_:)` turns an error into a
sentence for the user. The diff and checks views word some errors their own
way.

## What is loaded, and when

```mermaid
sequenceDiagram
    participant App as WindowModel
    participant C as GitHubClient
    participant gh as gh CLI
    participant API as api.github.com

    App->>C: viewer()
    C->>gh: gh auth token
    gh-->>C: token
    C->>API: GET /user, organizations query
    API-->>App: profile and accounts

    Note over App,API: First load of an account
    App->>API: search involves:@me and the attention searches (scoped to the account)
    App->>C: pullRequests(ids), then the lists show
    App->>API: search every open pull request: IDs and the viewer's repository permission
    Note over App,API: only pull requests in repositories the viewer can push to load
    App->>C: pullRequests(ids not loaded yet)

    loop every refresh
        App->>API: one request: search updated:>=last refresh (open), (closed), and the attention searches
        App->>C: pullRequests(changed, watched, and unsettled ids)
    end
    App->>C: repositories(owner) on ⌘R or 10 minutes after the last try

    Note over App,API: When a pull request opens
    App->>C: pullRequestDetail, mergeReadiness, pullRequestDiff, checks
    loop every 10 seconds while any of its screens shows
        App->>C: pullRequestRevision
        App->>C: pullRequestDetail when the update time moved
    end
```

| Call | Source | Notes |
|------|--------|-------|
| `viewer()` | REST `/user` and GraphQL | The profile comes from REST because GraphQL's `email` needs a scope `gh` does not request. |
| `pullRequestHits(matching:)` | GraphQL search | The pull requests a search finds, each with whether the viewer can push to its repository, 100 per page and at most 1,000. `pullRequestIDs(matching:)` returns only the IDs. `PullRequestSearch` builds the queries. |
| `pullRequestHits(matchingEach:)` | GraphQL search | Several searches as one request, which costs one point. A search with more than 100 results runs again through `pullRequestHits(matching:)`. |
| `pullRequests(ids:perRequest:)` | GraphQL | Pull request fields by ID, 2 requests at a time. A first load asks for 10 per request, a refresh for 25. Hermes then sends one more request per 25 pull requests whose checks failed or that may be missing a required check. The response shows whether a required check failed or is missing. |
| `search(_:)`, `searchItems(_:after:)` | GraphQL search | The results that the iOS Search tab shows. `search(_:)` returns the first 20 pull requests and issues and the first 5 repositories in one request. `searchItems(_:after:)` returns the next 20 pull requests and issues. Both throw at once when GitHub rate-limits the request, so the tab can show a message. |
| `viewerTeams()` | REST `/user/teams` | The teams the viewer is on, to match against a pull request's requested reviewers. |
| `repositories(owner:)` | GraphQL | Non-archived repositories the account owns that the viewer can push to (write, maintain, or admin), with open issue counts and the sizes that GitHub reports. Pages every repository with only its permission, then counts issues for the ones kept. |
| `issues(repository:pageSize:after:)` | GraphQL | One page of a repository's open issues. Loaded when the list is shown. |
| `pullRequestDetail` | GraphQL | Description, comments, reviews, requested reviewers, commits, review threads, and the reactions to the description, comments, and reviews. |
| `pullRequestRevision` | GraphQL | Head commit, update time, and which changed files the viewer marked viewed, 100 files a page. The cheap call for polling. |
| `pullRequestDiff` | REST | Unified diff text. Throws `diffTooLarge` when GitHub refuses to render it. |
| `pullRequestFiles` | REST `/pulls/{number}/files` | Every changed file with its patch, for a diff that GitHub refuses to render. See [A diff built from the file list](#a-diff-built-from-the-file-list). |
| `checks(repository:commitOID:)` | GraphQL | Check runs and legacy commit statuses of a commit, and its workflow runs that wait for approval or failed to start. See [Workflow runs waiting for approval](#workflow-runs-waiting-for-approval) and [Workflow runs that failed to start](#workflow-runs-that-failed-to-start). |
| `approveWorkflowRun(repository:runID:)` | REST | Approves a workflow run that waits for a maintainer, so it starts. |
| `jobLogs(repository:jobID:)` | REST | The log of a GitHub Actions job. |
| `rerunJob(repository:jobID:)` | REST | Runs a failed GitHub Actions job again, with the jobs that depend on it. |
| `rerunFailedJobs(repository:runID:)` | REST | Runs the failed and cancelled jobs of a workflow run again. |
| `submitReview` | GraphQL mutations | See [diff-viewer.md](diff-viewer.md). |
| `addReaction(_:to:)`, `removeReaction(_:from:)` | GraphQL mutations | Adds or removes the viewer's reaction and returns the subject's reactions. The subject is a pull request, issue, comment, or review, passed as its node ID. Adding a reaction that the viewer already has changes nothing. Removing a reaction that the viewer doesn't have fails. |
| `mergeReadiness(repository:number:rulesBranch:)` | GraphQL | GitHub's merge state for a pull request, the methods its repository allows, the viewer's default method, whether the viewer can push, and the names of the required checks. See [Required checks that never report](#required-checks-that-never-report). |
| `mergePullRequest(pullRequestID:method:expectedHeadOID:)` | GraphQL mutation | Merges one pull request that is not in a stack. GitHub refuses it when the head has moved. |
| `enableAutoMerge(pullRequestID:method:expectedHeadOID:)` | GraphQL mutation | GitHub merges with the method once every requirement passes. |
| `disableAutoMerge(pullRequestID:)` | GraphQL mutation | Turns auto-merge off. |
| `markReadyForReview(pullRequestID:)` | GraphQL mutation | Takes a pull request out of draft. |
| `mergeStack(repository:upTo:method:expectedHeadOID:)` | REST | Merges a stack from the bottom up to one pull request, all or nothing, and waits for the result. See [Merging a stack](#merging-a-stack). |
| `merge(_:method:)` | GraphQL mutation or REST | Calls `mergeStack` for a stacked pull request and `mergePullRequest` for any other. |

The pull request fields load 10 per request because the query costs GitHub
about 100 ms per pull request, and GitHub answers HTTP 502 when a request
passes 10 seconds. Loading IDs first lets those requests run side by side.

### A diff built from the file list

GitHub refuses to render a diff of more than 300 files or 20,000 lines. The
Mac app then computes the diff from a clone. The iOS app loads the pull
request's file list with `pullRequestFiles`. `PullRequestFile.unifiedDiff(of:)`
then builds diff text from the list, and `DiffKit` parses that text the same
way as a diff from GitHub.

```mermaid
flowchart LR
    Diff["pullRequestDiff"] -->|rendered| Parser["DiffKit"]
    Diff -->|diffTooLarge, on iOS| Files["pullRequestFiles"]
    Files --> Build["unifiedDiff(of:)"] --> Parser
    Files -->|3,000 files or more| Error["diffTooLarge"]
```

- GitHub lists at most 3,000 files. For a pull request that reaches the limit,
  `pullRequestFiles` throws `diffTooLarge` instead of returning part of the
  files.
- GitHub sends at most about 20,000 lines of patches in one response. Files past
  that limit have no patch, and their line counts are 0. That's why
  `pullRequestFiles` requests 30 files at a time, although GitHub allows 100.
- GitHub also doesn't send the patch of a binary file or of a file whose diff is
  too large. For such a file, the built diff has a
  `Diff omitted +<additions> -<deletions>` line, which `DiffKit` parses as
  `FileContent.omitted`.
- An empty file, and a file that was renamed or copied without changes, also
  have no patch. For these files, `unifiedDiff(of:)` writes only the header
  lines, and `DiffKit` parses them as text files with no hunks.
- The list has no file modes. A file with only a mode change looks the same as
  a binary file, so its content is omitted too.

## Accounts

`ViewerProfile.accounts` is the personal account followed by the viewer's
organizations, sorted by login. Each window shows one account. The account's
lists live in the app's `GitHubStore` as keys into its tables, and they stay in
memory, so switching back to an account shows its lists at once while they
reload. A pull request or issue that leaves a list keeps its record and loads
again, since a window may be showing it. See [store.md](store.md).

## Bot filter

`PullRequest.isShown(showingAllBots:)` decides whether a list shows a pull
request. A person's pull request always shows. A bot's shows only when
`needsAttention` is true: a check failed, required or not, or it has merge
conflicts. An optional failure counts here because a person still has to look
at the pull request to merge it.
The Show All Bot Pull Requests setting turns the filter off.

## Required and optional checks

`PullRequest.checkState` is a `ChecksRollup`: passed, pending, failed,
optional failed, or missing. GitHub's own rollup is `FAILURE` when any check
fails, required or not, and `SUCCESS` when a required check never reported. So
`pullRequests(ids:)` and `item(_:)` send a second query for two kinds of
pull request:

- one with a failed rollup
- an open one with passed checks or no checks, unless GitHub's merge state is
  `CLEAN`, `HAS_HOOKS`, or `UNSTABLE`. Each of those states proves that every
  required check passed.

The query reads the head commit's first 100 checks with
`isRequired(pullRequestId:)`, which takes the pull request as an argument and so
cannot be part of `PullRequest.fields`. It also reads the names of
the checks that the pull request's `rulesBranch` requires.

| The required checks | `checkState` |
| --- | --- |
| One failed | `failed` |
| None failed, one is still running | `pending` |
| None failed or running, one never reported | `missing` |
| All passed or were skipped, or there are none | `optionalFailed` if another check failed, otherwise GitHub's rollup |

A repository that requires no checks has only optional ones, so a failure
there is `optionalFailed`. `failed` and `missing` count as failing in the Failing
filter and the attention inbox. `missing` shows as an orange question mark,
"Required check missing". Right after a push, a pull request can show it for a
few seconds, until GitHub creates the commit's checks. `optionalFailed` shows as a
yellow warning triangle, "Optional checks failed", and does not stop a pull
request from being "Ready to merge".

Hermes shows GitHub's rollup as is. When a newer run cancels an older one
(`cancel-in-progress`), GitHub still marks the commit as failed, and so does
Hermes. Fix the noisy workflow instead of filtering out superseded runs in
Hermes.

## Required checks that never report

GitHub leaves a required check out of a commit's checks until something
reports it. A workflow that doesn't run, or fails to start, reports nothing, so
every listed check can pass while GitHub blocks the merge.

`mergeReadiness` reads the names of the required checks from the rulesets and
classic branch protection of `PullRequest.rulesBranch`. A viewer with read access
can see both. For a stacked pull request, `rulesBranch` is the branch that the
stack targets, because GitHub applies that branch's rules to every pull request in
the stack. For any other pull request, it's the base branch.

```mermaid
flowchart LR
    R["Rulesets and branch protection<br/>of rulesBranch"] --> M["Check.missing"]
    C["Checks on the head commit"] --> M
    M --> E["Rows in the EXPECTED state:<br/>Not reported"]
```

`Check.missing(required:from:)` compares the names with the commit's checks. The
Checks tab lists each missing check in a "Required, not reported" section at the
top, and the overview's checks summary lists it after the failed checks. Hermes
lists missing checks only on open pull requests. It compares only names, so a
check counts as reported even when the rule expects it from another app.

## Stacks

A pull request carries its stack ID and its position in the stack.
`PullRequest.grouped` folds the pull requests of one stack into one group,
ordered by position, so a list shows a stack as one node.

## Items outside the lists

A closed pull request, or one in another account, is not in the lists.
`GitHubClient.item(_:)` loads a pull request or an issue by number in any
state. The command palette uses it for `repo#123`, and the detail pane uses
it to keep showing a pull request after it is merged or closed.

## Merging

`MergeChoices` in `GitHubKit` decides what a Merge menu offers and writes its
confirmation, for the Mac and for the iOS app. Both apps merge with
`GitHubClient.merge(_:method:)`. The rest of this section describes the Mac's
Merge button, and [ios.md](ios.md#merging) describes the iOS menu.

The Merge button in a pull request's header is enabled when
`MergeReadiness.blocker` is nil: GitHub's merge state is clean, has hooks, or
unstable (a check that is not required fails or still runs), the pull request
is not a draft, the repository allows a method, and the viewer can push. The
button uses the viewer's default method and its menu lists the other allowed
ones. A confirmation lists the pull requests that will merge. For a stacked
pull request, Hermes loads the stack with `GitHubStore.loadStack(of:)` before
it shows the confirmation, because the account's open list may not include
every member.

GitHub refuses to merge a draft, or a stack that has a draft below the pull
request being merged. While the pull request, or a
member below it in its stack, is a draft, a viewer who can push sees a Ready
for Review button in place of the Merge menu. The button marks each draft
ready for review, bottom first. It skips a confirmation, because a pull
request can be converted back to draft on GitHub. Then it reloads those pull
requests and the merge readiness of the open pull request. Marking a pull
request ready can start checks and request reviewers, so the Merge menu often
stays disabled until the checks finish and the reviews arrive.

When a missing review or check blocks the merge, or the branch is behind its
base, and GitHub's `viewerCanMergeAsAdmin` is true, the Merge menu offers
"Merge Without Requirements" with each method. It is the same merge call:
GitHub lets a viewer who may bypass the rules merge past them. The
confirmation is destructive and names what is unmet. The menu never offers the
bypass for conflicts, a draft, or a stacked pull request. For a stack, GitHub
bypasses rules only when the merge includes just the bottom pull request.

The Merge menu offers "Enable Auto-Merge" with each allowed method when the
repository allows auto-merge, GitHub's `viewerCanEnableAutoMerge` is true, and
something blocks the merge. GitHub can set that flag on a pull request that
can already merge, then reject `enablePullRequestAutoMerge` with "Pull request
is in clean status". That's why Hermes also checks the merge state. The entry
has no confirmation, because it can
be turned off before it fires. While it is on, the header shows an
"Auto-merge" badge with the method, and the menu offers "Disable Auto-Merge".
The menu doesn't offer auto-merge for a stacked pull request, because GitHub
can't auto-merge a stack.

When the repository allows only one merge method, "Merge Without
Requirements" and "Enable Auto-Merge" are plain buttons that use it, not
submenus with one entry.

When the Merge menu would have exactly one choice, both apps show a plain
button with that choice's title in its place. `MergeChoices.onlyChoice` returns
that choice.

### Merging a stack

GitHub refuses the `mergePullRequest` mutation for a stacked pull request.
Hermes merges a stacked pull request with GitHub's asynchronous merge call,
which also merges every open stack member below that pull request. GitHub
merges all of those pull requests or none of them.

GitHub merges in the background, so `mergeStack` sends the request and then
polls for the result:

```mermaid
sequenceDiagram
    participant C as GitHubClient
    participant G as GitHub
    C->>G: PUT /repos/{owner}/{repo}/pulls/{number}/merge-async with merge_method and sha
    G-->>C: 202, status pending, details.uuid
    loop once a second while the status is pending
        C->>G: GET .../merge-async/{uuid}
        G-->>C: 200, status pending, merged, enqueued, or failed
    end
```

`sha` is the pull request's head commit as the user saw it. GitHub refuses the
request when the branch's head is now a different commit.

`StackMergeState` decodes GitHub's answer to the request and to each poll. The
table lists what `mergeStack` does with each answer:

| GitHub's answer | What `mergeStack` does |
|-----------------|------------------------|
| `pending` | Polls with `details.uuid`. After ten minutes, it stops and throws `GitHubError.stackMergeFailed`. GitHub's `gh stack` extension uses the same interval and the same limit. |
| `merged` | Returns. |
| `enqueued` | Returns. The base branch has a merge queue, which merges the stack later. |
| `failed` | Throws `GitHubError.stackMergeFailed` with `details.message`, for example "Required status check "build" is expected." Every pull request in the stack stays open. |
| HTTP 400 | Throws `GitHubError.http`. GitHub refuses the request at once when the pull request is a draft, is closed, or has a head commit other than `sha`. |
| HTTP 409 | Throws `GitHubError.http`. A merge of this pull request is already running. |

GitHub checks for an unmet branch rule, a conflict, and a draft below the pull
request while the merge runs, not when it accepts the request. A poll then
returns `failed` for any of them.

GitHub keeps merging when a poll can't reach it. When a poll fails with a
`URLError`, `mergeStack` polls again a second later. So when a phone loses its
network or iOS suspends the app in the middle of a merge, `mergeStack` still
returns the result.

GitHub usually returns an error's reason in a top-level `message`. An HTTP 400
or 409 from this call has the same body as a poll's answer, with the reason in
`details.message`. `GitHubClient.error(for:body:now:)` reads the
reason from either field.

## Workflow runs waiting for approval

A repository can require a maintainer to approve GitHub Actions runs from a fork before
they start. Until then GitHub creates the run's check suite with the conclusion
`ACTION_REQUIRED` and no check runs. The commit's `statusCheckRollup` leaves it out, so a
required check the run would report is missing, and the pull request is blocked while
every listed check has passed.

`checks(repository:commitOID:)` also reads the commit's first 100 check suites and keeps
each one that concluded `ACTION_REQUIRED` and has a workflow run. The Checks tab and the
overview's checks summary list those runs above the checks, with an Approve button that
calls `approveWorkflowRun` for each and then reloads the checks. The reload runs even when
GitHub refuses a run, so the row shows what still waits. GitHub can approve a commit's
other waiting runs along with the first and then refuse the rest, so a refusal shows an
error only when the reload still finds a run waiting. While a run waits, the checks reload
every 10 seconds, so an approval on github.com clears the row.

```mermaid
sequenceDiagram
    participant V as Checks view
    participant S as GitHubStore
    participant G as GitHub
    S->>G: checks: statusCheckRollup + checkSuites
    G-->>S: checks, suites (CI: ACTION_REQUIRED, no runs)
    S-->>V: awaitingApproval = [CI]
    V->>G: POST /actions/runs/{id}/approve
    V->>S: loadChecks, 3 seconds later
    S->>G: checks
    G-->>S: CI's jobs, queued
```

## Workflow runs that failed to start

When GitHub can't start a workflow run, for example because the workflow's file is
invalid, the run's check suite concludes `STARTUP_FAILURE` and has no check runs. GitHub
leaves the run out of the commit's checks, so any required check that the run would
report is missing.

Along with the commit's checks, `checks(repository:commitOID:)` returns each workflow
whose latest run on the commit failed to start. The Checks tab and the overview's checks summary list them above the checks as
"Failed to start", each with a button that opens the run on GitHub. The row has
no re-run button, because someone usually has to fix the workflow file first.

## What a refresh loads again

GitHub's search can trail a change by up to a minute, and some changes never
reach it: a check that finishes does not update its pull request. So each
refresh also loads by ID, which is exact:

- the pull requests the account's windows show, up to 100
  (`PullRequestChanges.watchLimit`): the open ones, those with a session, the
  attention inbox, then the lists on screen, in that order. When the
  attention inbox is on screen, it lists every member of a stack, so the
  members that don't need the viewer's attention load too. `AppStore` collects
  these pull requests from its windows.
- every held pull request whose checks have not passed, so a finished check or
  a re-run shows.

A pull request loaded this way carries its `state`, so one that merged or
closed leaves the list without waiting for the search. A pull request opened by
number, which is in no list, loads again on its own.

## Images attached on github.com

An image that someone attaches to a pull request, an issue, or a comment has a
permanent URL on github.com. The path is `/user-attachments/assets/<id>`, or
the older `/<owner>/<repo>/assets/<id>`. When the repository is private, that
URL loads only with a github.com session, which Hermes doesn't have.

`GitHubClient.loadableURL(for:on:)` returns a URL that loads without a session.
It sends the image's URL, and the repository that the page belongs to, to
GitHub's Markdown renderer, `POST /markdown`. GitHub responds with HTML that
contains a signed URL on `private-user-images.githubusercontent.com`. When GitHub doesn't sign the
image, the method returns the original URL.

A signed URL expires after 5 minutes, but a Markdown page stays open much
longer. So `MarkdownUI` requests the signed URL when the page loads the image:

- `renderer.js` changes an attached image's `src` to
  `hermes-md://bundle/github.com/<path>`. An image at any other URL loads
  directly.
- `BundleSchemeHandler` restores the github.com URL, gets the signed URL from the
  `signImageURL` environment action, downloads the image, and passes it to the page.
- `MarkdownUI` has no GitHub client, so the app supplies the action:
  `MainView` in `Hermes` on the Mac, and `MainView` in `MobileShell` on iOS.
  The Mac's diff table hosts its rows and popovers outside the window's SwiftUI
  view tree, so `DiffTableView` passes the action to them.

```mermaid
sequenceDiagram
    participant P as Markdown page
    participant H as BundleSchemeHandler
    participant C as GitHubClient
    participant G as GitHub
    P->>H: hermes-md://bundle/github.com/<path>
    H->>C: signImageURL
    C->>G: POST /markdown
    G-->>C: HTML with the signed URL
    C-->>H: the signed URL
    H->>G: GET the signed URL
    G-->>H: the image
    H-->>P: the image
```

The Mac's image window loads its image through the same handler. The iOS sheet
uses the system's in-app browser, which can't load `hermes-md://` URLs, so the
sheet requests its own signed URL. See
[Markdown](ios.md#markdown).

`loadableURL` reads the repository's owner and name from the `baseURL` of the
`MarkdownView` or `MarkdownDiffView`. For a Markdown file in a local working
tree, `baseURL` is a file URL, so attached images load from their permanent URLs.

## Writes

Most writes are GraphQL mutations on a pull request, such as a review, a
merge, or a file marked viewed. GitHub Actions writes, such as approving a run
or running jobs again, are REST `POST`s. Publishing a relay tenant commits a
file to the account's `.github-private` repository with a REST `PUT`. See
[Finding a tenant without a link](relay-client.md#finding-a-tenant-without-a-link).
A stack merges with a REST `PUT`, described in
[Merging a stack](#merging-a-stack).

A write that `GitHubClient` sends waits out a rate-limit pause like any
request, but never retries. See [The client](#the-client).

Live tests that write use `bojanrajkovic/hermes-playground` only.

## Rate limits

GitHub has an hourly quota of points and a secondary limit on bursts, which
also caps the server time GraphQL queries use per minute. A large
organization trips the secondary limit long before the quota, so Hermes:

- loads pull requests and issue counts only for repositories the viewer can
  push to. A first load also loads every pull request that involves the
  viewer, from any repository. A refresh adds new pull requests that the
  viewer opened, reviewed, was asked to review, or was mentioned in. Anything
  else opens on demand from a link or ⌘K.
- loads pull request details 2 requests at a time.
- sends a refresh's searches as one request. GitHub charges a request at least
  one point, and several small searches together still cost one.
- keeps a first load's progress when it fails part way, and continues from
  there on the next refresh.
- pauses every request when GitHub reports over HTTP a used-up rate limit that
  resets within 5 minutes, and retries the list loads when the limit resets
  within a minute. See
  [The client](#the-client).

Every request logs one line under the `com.coderinserepeat.hermes` subsystem,
category `github`: what it was, its status, size, time, and rate limit
headers.

```bash
/usr/bin/log stream --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "github"'
```

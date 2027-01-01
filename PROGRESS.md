# Progress

What is built and works, and what is known not to work or is unverified.
[PLAN.md](PLAN.md) lists the documents that explain each part.

## Built and working

**Accounts and lists**

- Sign-in through the GitHub CLI. A startup screen explains a missing or
  logged-out `gh` and shows the command that fixes it.
- An account picker for the personal account and the viewer's organizations.
  The choice is remembered.
- Open pull requests and repositories per account. Issues load per repository,
  30 at a time.
- One store of GitHub state for the app (`GitHubStore`). The sidebar's issue
  count and the repository's Issues list read the same field, which the
  repository load and every issue page update. See [plans/store.md](plans/store.md).
- Pull request lists and repositories show at launch from a cache of the store in
  `~/Library/Caches/Hermes/store.json`, saved every 2 minutes and on quit. Issue lists aren't
  cached. The first refresh loads only what changed since, and every fetch replaces what the
  cache restored. An account that loaded over a day ago starts empty, another `gh` user's
  cache is dropped at sign-in, and a cache this build can't read is deleted. See [plans/store.md](plans/store.md#cache-between-launches).
- The attention inbox, "Needs Your Attention": review requests, your pull requests that need action or can merge, new commits since your review, and mentions, grouped by repository and ranked by reason. See [plans/attention-inbox.md](plans/attention-inbox.md).
- Webhook forwarders, off by default: with "Get changes as they happen" on in Settings, a change in one of your own repositories, or in an organization you own and picked, shows in about two seconds. See [plans/webhooks.md](plans/webhooks.md).
- Relay setup: "Set Up a Relay…" in Settings and in first-run setup takes an account the user owns, a relay server, and an invite code. It checks that the relay answers, opens GitHub to create the account's App, hands the App's secrets to the relay, and then offers the App's install page and the join link for members. Several accounts can each have a tenant. See [plans/relay-client.md](plans/relay-client.md).
- Relay tenants: opening a `hermes://relay.join` link joins a tenant and signs in through the browser. Hermes tells the relay which organization a tenant belongs to, when it knows, so the relay can tell a member with no repository yet from someone outside it. Each tenant keeps a connection to its relay, and a change in a repository the tenant covers reloads its pull request, and the review threads or checks on screen, at once. Those repositories get no webhook forwarder. When a repository is renamed, deleted, archived, or transferred, Hermes reloads the account's repository list at once. Creating a repository or joining a team changes the repositories a tenant covers, and the relay closes the connection so Hermes reconnects. Hermes then reloads the repository list of each account that gained or lost a repository on that account's next refresh. Settings shows each tenant's connection, when it last sent an event, and its relay's commit. Connections are logged at notice level, so `log show` keeps them, and each event at info level. See [plans/relay-client.md](plans/relay-client.md#checking-a-tenant).
- Applied payloads: a forwarder's or a relay's delivery about a pull request's title, labels, draft state, state, reviewers, or auto-merge changes its row at once with no request. New commits change the row at once and then load the rest. An edited description, a review request, a conversation comment, and a review show in the open pull request at once. So do a reply in a review thread, a thread being resolved or reopened, a commit status, and a check run. A delivery that arrives late does not undo a newer one, and a load that was running when a delivery was applied runs once more. Deliveries write to the store whether or not a screen is up, so a tab opened later shows them. A delivery about a plain issue reloads that issue and its repository's issue list, not the whole account. See [plans/webhooks.md](plans/webhooks.md).
- Relay discovery: an owner can publish a tenant as `hermes-relay.json` in the account's `.github-private` repository, after confirming. Publish is on the tenant's row in Settings, also for a tenant the owner joined by a link. Hermes looks there once a launch for each of the viewer's accounts and offers a tenant it finds, so members need no join link. A tenant turned down is not asked about again, and Settings lists it with a Connect button.
- Ignored repositories: a list in Settings, picked from the repositories Hermes has loaded. Their pull requests leave every list, the sidebar, and ⌘K. In a release build, the list syncs with the iOS app through iCloud. See [plans/store.md](plans/store.md#the-ignore-list). `HERMES_SHOW_IGNORED=1` switches the list off for one run.
- Inbox navigation: filters across repositories, then the repositories, with one list in the middle column.
- Back and forward: ⌘[ and ⌘] and the list column's chevron buttons return to the window's
  earlier sidebar scope, list, item, and tab. Each window has its own history. Switching accounts
  clears it. See [plans/architecture.md](plans/architecture.md#back-and-forward).
- Local stacks: a repository with a checkout has a Local tab of its stacked
  branches, and a branch with no pull request opens a read-only diff against
  its parent. The stack switcher includes local branches above a pull request.
- Stacks: stacked pull requests are grouped in the lists, and the detail pane
  has a stack switcher.
- The bot filter: a bot's pull request shows only when a check fails or it
  has merge conflicts.
- Failed checks that merging does not require show as a yellow warning, not a
  red failure, and do not count as failing in the Failing filter or the
  attention inbox.
- A pull request whose required check never reported shows "Required check
  missing", and counts as failing in the Failing filter and the attention inbox.
- The lists refresh every 15 seconds while Hermes is in front, on a timer in
  the background (30 seconds to 5 minutes, 1 minute by default), when the app
  becomes active, and on ⌘R. The first load shows the viewer's own pull
  requests before the rest of the account; later refreshes fetch what changed
  and load the pull requests on screen again by ID, so they do not wait for
  GitHub's search. Only repositories the viewer can push to load in full.
- First-run setup: a sheet confirms the signed-in account, asks where
  checkouts live, and offers webhook forwarders, relay setup, and
  notifications.
- Notifications while Hermes runs. Hermes posts one for each event that a relay
  sends with a reason, and one for each pull request that became ready to merge,
  got new commits after a review, or got conflicts. Settings has a switch for each reason. See
  [plans/notifications.md](plans/notifications.md#on-the-mac).
- The command palette: fuzzy search over repositories, pull requests, and
  issues, and `repo#123` references to items outside the lists.

**Pull request and issue panes**

- A pull request has four tabs: Conversation, Files, Checks, and Sessions.
- Conversation shows the description, comments, review summaries, commits,
  linked issues, and a checks summary, with Markdown rendered as on github.com.
  Images attached on github.com load from signed URLs. See
  [plans/github.md](plans/github.md#images-attached-on-githubcom).
  A linked issue can be in another repository.
- A comment box at the end of a pull request's or an issue's conversation
  sends a comment outside any review. Unsent text is saved beside the item's
  review drafts, so it survives switching items and quitting.
- Merging from the Merge menu, with the methods the repository allows:
  merging now, merging past unmet requirements when GitHub allows a bypass, and
  turning auto-merge on or off, with a badge in the header while it is on.
  While the pull request, or any pull request below it in its stack, is a
  draft, a Ready for Review button replaces the Merge menu. The button marks
  each of those drafts ready for review.
- An issue pane shows the description, comments, assignees, labels, and the
  pull requests that close it, including ones in other repositories.
- Descriptions, comments, review summaries, and the comments in review threads
  show their reactions in these panes, in the diff, and in the iOS app. Clicking
  a reaction adds or removes the user's own reaction. A smiley button in the
  card's header lists GitHub's eight reactions. See [plans/store.md](plans/store.md#which-answer-wins).

**Diff viewer**

- Unified and side-by-side layouts, a file tree with a filter, sticky file
  headers, and collapsing files by marking them viewed. A pull request's viewed
  marks sync with GitHub both ways.
- Syntax highlighting for 16 languages and intraline change emphasis.
- Context expansion around hunks.
- Find in the diff (⌘F). It searches the visible lines of every file,
  including collapsed files, and opens a collapsed file to show a match. It
  skips unexpanded context, files shown as rendered Markdown, and large files
  that show a notice instead of the diff.
- Rendered Markdown diffs with Mermaid. Clicking an image opens it in a lightbox window.
- Go to definition for Swift, TypeScript, TSX, JavaScript, Go, Rust, C#,
  Python, Ruby, Bash, and HCL, in a popover over the identifier that can move
  into a docked pane. In JavaScript, TypeScript, Python, and Rust, clicking a
  name imported from a library shows its import line. In every language but Bash
  and HCL, clicking a local variable or a parameter shows its declaration in the
  same file. See
  [plans/diff-viewer.md](plans/diff-viewer.md#local-variables-and-parameters).
- Find references with ⌘-click or the line's right-click menu, in the same
  popover. In those 11 languages, the list leaves out a comment or string
  that only mentions the name.
- A file header's name opens the whole file in the docked pane at its first
  change.
- A pull request's diff reloads in place when the head commit changes, and
  keeps the scroll position.
- A diff that GitHub refuses to render is computed from a local bare clone.
- Local diffs: a session's worktree against its base, and one branch of a
  local stack against its parent.

- Failed or cancelled GitHub Actions jobs can be run again from the Checks
  tab: one job from its header or right-click menu, a workflow's failed jobs
  from the menu, or every failed job from the button under the list.

- `hermes://` links open repositories, issues, pull requests, stacks,
  comments, review threads, and file lines. They use GitHub's own paths.
  Hermes declares `http` and `https`, so link routers such as Switchbar list
  it. A github.com pull request, issue, or stack link opens in Hermes. Hermes sends
  any other web link to the browser picked in Settings. See
  [plans/deep-links.md](plans/deep-links.md#web-links).

- Several windows, each on its own account. New windows come from ⇧⌘N, Open
  Link in New Window… (⌥⌘O), ⌥↩ in ⌘K, row menus, and `?window=new` links.
  Windows come back after a relaunch when macOS keeps windows on quit, with
  their pull request tab and open list groups. Closing the last window leaves
  Hermes running. A link that launches Hermes opens in a new window.

**Reviews**

- Line and range comments from the gutter, replies to threads, and comments on
  blocks of a rendered Markdown file.
- A line with comments shows a badge. The line's threads, drafts, and composer
  open in a popover over it, so the diff has no rows of its own for comments.
- Drafts are saved on disk per pull request and survive quitting.
- Finishing a review sends every draft as one review, on the pull request's
  current head commit.
- Outdated drafts are listed, and each can be moved to a new line or deleted.

**Checks**

- Checks grouped by workflow with a rollup, refreshed every 10 seconds while
  any check is queued or running, a workflow run waits for approval, or a
  required check is missing.
- Required checks that nothing has reported show as "Not reported", first in
  the Checks tab and after failed checks in the overview.
- Steps for a running GitHub Actions job, and the log once it finishes.
- The log viewer: groups, ANSI colors, timestamps, search, and opening at the
  first error.
- Summaries for check runs that are not Actions jobs, and descriptions for
  legacy commit statuses.
- Workflow runs from a fork that wait for a maintainer show above the checks,
  in the Checks tab and the overview, with an Approve button.
- Workflow runs that GitHub couldn't start also show above the checks, each with
  a button that opens the run.

**Sessions**

- Local Claude Code sessions in an embedded Ghostty terminal, started from a
  pull request or an issue, with or without Remote Control.
- Cloud sessions on a cloud environment saved in Settings. They run in the
  embedded terminal, without a local worktree.
- A worktree per session branch under
  `~/Library/Application Support/Hermes/worktrees`. An existing worktree of
  the branch is reused.
- A session for a pull request from a fork reviews it on a local `pr-<number>`
  branch fetched from `refs/pull/<number>/head`. It can't push to the fork.
- Cloning a repository that has no local checkout.
- The session screen: terminal beside a diff of the worktree that reloads as
  files change, under one header with the session's origin, environment,
  branch, and buttons.
- Closing a session can remove its worktree, and asks before deleting
  uncommitted work.
- A session started from an issue links to the pull request opened from its
  branch.

**Relay**

- A Cloudflare Worker in `relay/` that registers tenants: an account's owner
  sends an invite code and their GitHub App's credentials, and the relay stores
  them in that tenant's Durable Object. An invite code registers one tenant,
  and the operator makes each one with `POST /invites`. It checks the signature of the App's
  webhook deliveries and deletes a tenant when its App is uninstalled. A user
  can sign in through the tenant's App in the browser and open a socket, which
  the relay closes after eight hours. It sends each delivery, unchanged, to the
  sockets of the users who can see its repository, and closes every socket
  when a delivery says someone's access changed. For a `repository`
  event, it sends the delivery first and then closes every socket. A user who can see no
  repository keeps their socket, unless GitHub says they are outside the
  organization Hermes names. A workflow attests the
  bundle and deploys it, and another checks hourly that the script Cloudflare
  runs is one the first attested. It runs at `hermes-relay.services.coderinserepeat.com`. See [plans/relay.md](plans/relay.md).
- The relay sends notifications through Apple to phones that ask for them:
  review requests, reviews, comments, mentions, and failed checks. It also wakes
  a phone with a silent push when a pull request's state may have changed. The
  relay sends both only when the operator has set an Apple push key. See
  [plans/relay.md](plans/relay.md#notifications).
- A connected client can ask for reasons. The relay then adds the notification
  reason to each event that should notify the client's user. No app asks yet.

**Build and tests**

- `make relay-check` type-checks, lints, checks the formatting of, tests, and bundles the relay.
- `make build` produces a signed `build/Hermes.app`. `make test` runs the unit
  tests of every target.
- Tests that need the network, a real terminal, or a person to look at a PNG
  run only when their environment variable is set. See
  [plans/build-system.md](plans/build-system.md).
- `renovate.json` sets which dependency updates Renovate opens and which it
  merges. See [plans/build-system.md](plans/build-system.md#dependency-updates).
- Publishing a GitHub release runs `release.yml`, which signs, notarizes, and
  attests the app and attaches the zip. See
  [plans/build-system.md](plans/build-system.md#release).

**iOS**

- The iPhone and iPad app builds for iOS 27.1 from this package. `make ios`
  builds it for the simulator, and CI runs `make ios`. `make testflight`
  uploads a build from a developer's Mac. See [plans/ios.md](plans/ios.md).
- The app signs in with GitHub's device flow and stores each user's tokens in
  the Keychain. More than one user can be signed in. An account menu switches
  between users, adds a user, and signs the current user out.
- The app refreshes a user's access token before it expires, and signs the
  user out when GitHub rejects the refresh token. After any other failure, it
  keeps the tokens and tries again on the next request.
- If the profile request fails after the user approves a code, Try Again sends
  only that request.
- After sign-in the app shows the Inbox, Repositories, and Search tabs. The
  Inbox lists an owner's open pull requests under the Mac's Inbox filters, with
  one card for each repository. A menu on the title switches the filter, and
  Needs You is selected at launch. A tap on a repository's header collapses or
  expands the repository, and a collapsed repository stays collapsed until the
  app quits. The Repositories tab lists the repositories that have open pull
  requests or open issues, and a tap on a repository shows its pull requests
  and its issues.
- A tap on an issue opens its page: the title, labels, and assignees,
  then the description, the linked pull requests, and the comments.
- The pull request and issue pages have a box at the bottom for a comment that
  isn't part of a review. Unsent text is saved on the device. See
  [plans/ios.md](plans/ios.md#the-comment-box).
- The Search tab finds the loaded pull requests and issues by title, and by a
  reference such as `repo#123`. For a reference to a number that isn't
  loaded, the tab shows a row that loads the item from GitHub. When the
  user types words, the tab also lists the pull requests, issues, and
  repositories that GitHub's search finds. See [plans/ios.md](plans/ios.md#search-on-github).
- The account menu has a picker for the owner whose lists show: the user, or
  one of the user's organizations. The app saves the selection for the next launch.
- The user can ignore a repository by swiping its row in the Repositories tab.
  The account menu opens a sheet where the user can add and remove ignored
  repositories. The list syncs with the Mac app through iCloud. See
  [plans/ios.md](plans/ios.md#ignored-repositories).
- The app saves the lists when it goes to the background, and shows them at
  the next launch before GitHub responds.
- A tap on a pull request opens its page. The page shows the title, the author,
  the branches, and a status line. The status line says what blocks the merge,
  or that the pull request is ready to merge, merged, or closed. Under the
  status line are rows for the changed files, the checks, and the stack, then
  the description and a timeline with review threads.
  On an unfolded phone or an iPad, the lists are in a pane beside the page. A
  sidebar button hides or shows the pane. In portrait, the pane hides when the
  user opens an item or its files. See
  [plans/ios.md](plans/ios.md#hiding-the-list-pane).
- An open pull request's page has a Review button and a Merge menu. The menu
  offers the merge methods that the repository allows, merging past unmet
  requirements, and auto-merge. The app asks for confirmation before a merge.
  A draft shows a Ready for Review button in place of the menu. A stacked
  pull request merges with the ones below it. See
  [plans/ios.md](plans/ios.md#merging).
- The Checks row opens the checks, grouped by workflow. A tap on a check opens
  a page with the log of a finished job, the steps of a queued or running job,
  or the check's summary. If the app has nothing to show for a check, the tap
  opens its link instead. The log has Find, line wrapping, timestamps, and
  sharing. A failed job's page has a button that runs the job again, and a
  button at the end of the list runs all the failed jobs again. See
  [plans/ios.md](plans/ios.md#checks).
- The Stack row opens a list of the stack's pull requests, including the merged
  and closed pull requests. A tap on a pull request shows its page.
- The Files changed row opens the diffs of the pull request's changed files in
  one scroll, with syntax colors and the changed words emphasized. A button
  switches between the unified and the side-by-side layout. The app remembers
  one layout for a narrow screen and one for a wide screen. Each file has a header that sticks to the top
  while its lines scroll. The header shows the kind of change, line counts,
  review comment count, pending comment count, and a circle that marks the
  file as viewed on GitHub. A viewed file collapses to its header, and a tap
  on a header collapses or expands the file. The viewed count and the pull
  request's line counts are always visible under the title. The Jump to File
  button opens a list of the files, and a tap on a file scrolls to it. A
  comment that somebody else added since the user's last visit has a "New"
  badge. On an unfolded phone or an iPad, the pull request's page is in the
  pane beside the diff. See [plans/ios.md](plans/ios.md#files-and-diff).
- When GitHub refuses to render a large diff, the app builds it from the pull
  request's file list. A file whose diff GitHub didn't send shows a notice. See
  [plans/github.md](plans/github.md#a-diff-built-from-the-file-list).
- Review threads and the user's pending comments show as cards under their
  lines, in the diff and on the whole-file page. A resolved thread is
  collapsed to one line until a tap expands it. A tap on a line's comment badge,
  or a long press on a line, starts a comment. A drag after the long press
  extends the comment over a range of lines. The user can reply to a thread, and edit or delete a
  pending comment. Pending comments and unfinished text are saved on the
  device. When a push removes the line of a pending comment, the user can move
  the comment to another line. The Review button submits the pending comments as one review with a
  summary and a verdict: comment, approve, or request changes. See
  [plans/ios.md](plans/ios.md#comments).
- A tap on an identifier in a diff opens a sheet with its definition, and the
  sheet lists the lines that use the name. The app downloads the repository at
  the head commit and searches it. It downloads on Wi-Fi, and on cellular data
  when the user turns on "Download Repositories on Cellular". Without the
  download, a lookup searches the pull request's changed files, and the sheet
  offers to download the repository. A bar under the diff's title shows the
  download's progress. When the pull request gets a new head commit, the app
  stops downloading the old one. A commit's files expire 7 days after their
  last use. See
  [plans/ios.md](plans/ios.md#code-navigation).
- A hunk's row in a diff has buttons that show the lines that the diff leaves
  out. Open File, in the menu of a file's header and in the definition sheet,
  shows the whole file at the head commit. That page marks the lines that the
  pull request added or changed. It shows the same comments as the diff and
  opens the same definition sheet. A note at the top shows how many
  threads are on deleted lines, and a tap on the note shows the first one in the diff. A long press on a line outside the diff shows
  a note that GitHub accepts comments only on lines in the diff. A Markdown file's menu has
  Rendered, which shows the file as a page with its changes marked and its Mermaid diagrams
  drawn. The app reads a file from the downloaded repository, and from GitHub
  when it doesn't have the download. See
  [plans/ios.md](plans/ios.md#file-contents).
- Tapping an image in a description or a comment opens it in a sheet inside the
  app, where the user can pinch to zoom. See [plans/ios.md](plans/ios.md#markdown).
- The app opens `hermes://` links, and a link in a comment that points to a
  pull request or an issue. "Open in Hermes" in the share sheet opens a
  github.com link in the app. A link to a pull request's file, line, or review
  comment opens the changed files at that place. A stack link opens the stack
  page. See [plans/ios.md](plans/ios.md#links).
- The app gets live updates through a relay. It asks once whether to join each
  tenant that the signed-in users' accounts publish, and it also asks when the
  user opens a `hermes://relay.join` link. The sign-in opens in a browser sheet
  in the app. The Relays sheet, in the account menu, shows each tenant's state,
  and the avatar button gets a badge when a tenant needs the user's attention.
  When a user signs out, the app forgets the tenants that the user joined. After
  the last user signs out, it forgets every tenant. In the background, the app
  closes the connections. When it returns, it connects again and reloads the
  lists. See
  [plans/relay-client.md](plans/relay-client.md#on-iphone-and-ipad).
- A relay can send notifications to the app. The app asks once whether the user
  wants them. The Notifications sheet, in the account menu, has a
  switch for each reason: review requests, reviews, comments, mentions, failed
  checks, new commits after a review, ready to merge, and conflicts. A tap opens
  the pull request, comment, or review. See
  [plans/notifications.md](plans/notifications.md).
- The lists poll GitHub while they're on screen, and reload when the user
  pulls a list down.

## Known limits

**Does not work**

- **Sessions do not survive quitting.** The session list lives in memory and
  the terminals end with the app. Worktrees and branches stay on disk.
- **Go to definition and find references are pointer-only.** A click,
  ⌘-click, or right-click on an identifier starts the lookup. There is no
  keyboard command for either.

**Unverified**

- **The relay's membership question.** The relay asks GitHub
  `GET /user/memberships/orgs/{org}` only when an organization's App reaches
  none of the user's repositories. Its tests stand in for GitHub. Every real
  sign-in so far reached repositories, so no real token has made that call.
- **The relay's notifications.** The tests stand in for Apple and GitHub. No real
  push has reached a phone, and the iOS app doesn't ask for notifications. The
  relay assumes that a failed check suite's sender is the person who pushed the
  commit. Nobody has checked that against a real delivery.
- **Merging a stack from either app.** With the token from `gh`,
  `GitHubClient.merge` merged a stack of two pull requests in the playground
  repository. It threw an error with GitHub's reason when:
  - the pull request was a draft
  - a pull request below it was a draft
  - a required check never reported
  - the head commit had changed

  Nobody has:
  - merged a stack from the Merge menu of the Mac app or of the iOS app
  - checked that the Mac app's merge confirmation lists a stack member that
    isn't in the account's open list
  - merged a stack with a token from the iOS app's sign-in
  - merged a stack into a branch that has a merge queue
- **Approving a fork's workflow run.** Hermes reads waiting runs correctly from
  a public repository. Nobody has approved one from Hermes, which needs a pull
  request from a first-time contributor's fork.
- **Access changes on a personal account's tenant.** The relay checks access
  again when a delivery says someone's access changed. Nobody knows which of
  those events GitHub sends to a personal account's App, such as `member` when
  a collaborator is added. See [plans/relay-client.md](plans/relay-client.md).
- **The release workflow.** `release.yml` passes zizmor's auditor checks, but
  it hasn't run yet. The next published release is its first run. Installing
  with mise was tested against the v0.5.0 zip, not one the workflow built.

- **Syncing the ignore list.** Sync between real devices is untested, because
  the tests use a fake iCloud store and the simulator has no iCloud account. A
  Mac build signed with the Developer ID certificate and the provisioning
  profile launches. Two steps with the iCloud entitlement are also untested:
  notarizing the Mac app and archiving the iOS app.
- **The shared targets on iOS.** They compile for iOS, and the tests run on
  macOS. The iOS app runs the sign-in code, the code that loads and builds the
  lists, and the diff's models and syntax highlighting. The rest of the shared
  code has never run on iOS.
- **The iOS files and diff on a device.** In the simulator, the app showed
  them on the folded phone and on an iPad in both orientations. It showed an
  invented diff, and a pull request that a debug build loaded from GitHub
  using `HERMES_TOKEN`. Syntax colors showed for Swift and TypeScript. A public
  pull request with 251 files scrolled smoothly, and the diff followed a change
  of the system's text size. Nobody has:
  - scrolled a large pull request on a device
  - folded or unfolded a phone while the files were open
  - used VoiceOver on a diff
- **Writing to GitHub from the iOS app.** In the simulator, on the folded
  phone, a debug build using `HERMES_TOKEN` wrote to pull requests in the
  playground repository. It marked a file as viewed, added a line comment, a
  range comment, and a reply, submitted two reviews, and merged with two
  methods. It also used the comment box to post a comment on a pull request and
  on an issue. When GitHub refused a merge, the app showed GitHub's reason. Nobody
  has:
  - approved or requested changes, because the test pull requests were the
    viewer's own
  - turned auto-merge on or off, marked a draft ready, or merged past unmet
    requirements
  - seen GitHub refuse a viewed mark or a review, outside the tests' stub
  - written to GitHub from an iPad or from a physical device
- **Adding a reaction from either app.** With the token from `gh`,
  `GitHubStore.toggleReaction` added and removed reactions in the playground
  repository. The Mac app showed real reactions, and the iOS app showed invented
  reactions in the simulator. Nobody has:
  - clicked or tapped a reaction in either app and seen GitHub store it
  - opened the smiley button's menu
  - added a reaction with a token from the iOS app's sign-in
- **A whole sign-in on iOS, and a token refresh.** In the simulator, the app
  gets a code from GitHub and polls for approval. Nobody has approved a code,
  so the app has never saved a real token to the Keychain or run a refresh
  against GitHub. The tests run against a stub of GitHub. GitHub's
  documentation says that a device-flow token refreshes without a client
  secret, and the first real refresh will test that claim.
- **A real relay tenant on iOS.** The Relays sheet, the question whether to
  join, and the badge were checked in the simulator with invented tenants. That
  check stopped at the alert that iOS shows before the browser sheet. With a
  real tenant, nobody has joined, signed in, received an event, returned from
  the background, or signed out of the app.
- **Notifications on a device.** The question about notifications, the
  Notifications sheet, a tap on a notification, and the banner were checked in
  the simulator. A debug build also loaded a comment from GitHub and wrote its
  notification. The simulator can't run the extension or
  wake the app. Nobody has:
  - received a push from a relay
  - run the extension, or refreshed a token in it
  - woken the app with a silent push
- **Notifications on the Mac.** A debug build asked whether to turn notifications
  on. It then read an event from a file, loaded the pull request from GitHub, and
  posted a notification with provisional permission. Nobody has:
  - received an event with a reason from a relay
  - allowed notifications in macOS's own prompt
  - seen a banner, heard the sound, or clicked a notification
  - received a notification about a new state
- **The iOS lists on a device.** The lists, the owner picker, and the taps in
  them were checked in the simulator, with invented pull requests and with
  lists that a debug build loaded from GitHub using `HERMES_TOKEN`. Nobody has
  used them on a phone or an iPad.
- **Review threads and polling on the iOS pull request page.** The page was
  checked with invented data. A debug build also loaded a pull request's
  header, description, comments, and checks from GitHub using `HERMES_TOKEN`.
  Nobody has loaded review threads from GitHub, or watched the page poll.
- **Comment cards on a device.** The cards in the diff and on the whole-file
  page were checked in the simulator with invented threads, on an iPhone, a
  folded iPhone Duo, and an iPad. The scroll's frame rate was measured
  there too, with about 60 threads. The user has scrolled the diff's cards on a
  phone. Nobody has tested the whole-file page's cards on a physical phone, or
  any of the cards on an unfolded iPhone Duo or with VoiceOver.
- **A long timeline on a device.** The pull request page was scrolled in the
  simulator with about 60 invented threads. Nobody has scrolled a long pull
  request or issue page on a phone or an iPad.
- **Links on a device.** In the simulator, the app opened a pull request link,
  a link in a comment, and a Search row that loads an item from GitHub by
  number. With an empty cache, it also opened a repository link and a stack
  link that arrived at launch. Nobody has opened a link on a phone or an iPad.
  Nobody has tapped a linked pull request that is in another repository, on a
  device or in the simulator.
- **Go to Definition on a device, and on cellular data.** In the simulator, a
  debug build downloaded a public repository's archive, found a definition
  outside the changed files, and listed references. The simulator's network
  is never cellular, so only the tests of `ArchiveDownloadDecision` cover the
  wait on cellular data and in Low Data Mode.
- **An image attached in a private repository.** The Mac and iOS apps load an
  attached image from a signed URL that GitHub returns. Images attached in a
  public repository load from signed URLs in both apps. Nobody has checked an
  image attached in a private repository.
- **Check logs on a device.** The check page was tested in the simulator, with
  invented checks and with a failed job in a public repository. Both re-run
  buttons ran that job again. Nobody has used the page or shared a log on a
  phone or an iPad.
- **Issues, the stack page, and Search on a device.** They were checked in
  the simulator, with invented data and with data that a debug build loaded
  from GitHub using `HERMES_TOKEN`. Nobody has used them on a phone or an
  iPad.
- **GitHub's results in the iOS Search tab.** They were checked in the simulator
  with invented data. Nobody has signed in to the app and searched GitHub.
- **File contents on iOS on a device.** In the simulator, a debug build
  showed a public pull request's hidden lines, a whole file, and a rendered
  Markdown file. It read them once from the downloaded repository and once
  from GitHub, one file at a time. Nobody has tapped the comment badge of
  a real review thread on a rendered page.
- **The share extension on a device.** The extension calls
  `NSExtensionContext.open` first. In the simulator, that call doesn't open the
  app, so the extension opens the app through the responder chain. Apple doesn't
  document that method. Nobody has checked which of the two opens the app on a
  phone. In the simulator, a blank sheet shows until the extension's view
  loads. Nobody has checked how long it shows on a phone.
- **Touch in the side-by-side iOS diff.** Simulator screenshots cover
  only how it looks. Nobody has pressed the layout button or used the
  side-by-side layout with VoiceOver. Nobody has tapped a name, long-pressed, or
  dragged over lines in either half.
- **The iOS app on the unfolded folding iPhone.** The simulator can't unfold
  the device from the command line. The screens were checked on its folded
  display and on an iPad.
- **A TestFlight upload.** Nobody has run `make testflight`.

**Missing**

- Hermes reads, reviews, and merges pull requests, and marks drafts ready for
  review. It can't close pull requests, resolve threads, or edit or delete
  posted comments.
- Only github.com is supported, not GitHub Enterprise Server.
- GitHub's search returns at most 1,000 results, so Hermes lists at most
  1,000 open pull requests and 1,000 review requests per account. A pull
  request shows at most 250 commits, 50 requested reviewers, and 100 comments
  in each review thread. An issue shows its first 100 comments.
- Another person's new reaction shows only after something else reloads the pull
  request or issue. See [plans/webhooks.md](plans/webhooks.md).
- A definition lookup reads at most 40 files that contain the name. A
  references search reads at most 100 files and 500 matching lines.
- The iOS app can't show the files of a pull request that changes 3,000 files
  or more.
- Find references searches the head commit, so it doesn't list a use that the
  pull request deletes.
- On iOS, until the app has downloaded the repository, a lookup searches only
  the pull request's changed files. The code in the
  definition sheet isn't tappable. The whole-file page leaves out deleted
  lines and the comments on them. A comment that starts on the page covers only
  one line.

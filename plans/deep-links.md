# Deep links

Hermes opens `hermes://` links. A link is a github.com URL with
`https://github.com/` swapped for `hermes://`, so any GitHub link can be
turned into one by hand or by a script.

```
hermes://bojanrajkovic/airway/pull/94/files#diff-<sha256>R45
         └─ owner ─┘└ repo┘└ the rest of the github.com URL ┘
```

## What opens

| Link | Opens |
|---|---|
| `hermes://owner/repo` | The repository's pull requests |
| `…/issues/5` | The issue |
| `…/issues/5#issuecomment-123` | The issue, scrolled to the comment |
| `…/pull/12` | The Files tab |
| `…/pull/12#issuecomment-123` | The Conversation tab, scrolled to the comment |
| `…/pull/12#discussion_r456`, `…/pull/12/files#r456` | The Files tab with the thread's popover open on its line |
| `…/pull/12/files`, `…/pull/12/changes` | The Files tab |
| `…/pull/12/files#diff-<hash>` | The Files tab at that file |
| `…/pull/12/files#diff-<hash>R45` (`L45`, `R45-R50`) | The Files tab at that line, highlighted |
| `…/stack/97` | The stack's bottom pull request, with the stack expanded |

GitHub names a file in a `#diff-` anchor by the SHA-256 of its path, so Hermes
hashes the diff's paths to find it. An outdated thread has no line in the diff,
and its link opens its file instead.

Pasting a github.com or `hermes://` link into the command palette (⌘K) offers
one row that opens it.

## Web links

macOS sends `https://github.com` links to the default browser, so Hermes gets
them only through a link router such as Switchbar, Finicky, or Velja. The
router is the default browser and sends each link to an app by rule.

`Resources/Info.plist` declares the `http` and `https` schemes, because
Switchbar lists every app in `/Applications` or `~/Applications` that declares
`http`. Switchbar reads each app's Info.plist from disk instead of asking
LaunchServices, so Hermes shows up in Switchbar only after `make install`. The entry's `LSHandlerRank` is
`None`, so macOS never chooses Hermes for a web link on its own.

`LinkRoute` decides what happens to a link that arrives:

| Link | Goes to |
|---|---|
| A github.com pull request, issue, or stack | Hermes, the same as its `hermes://` form |
| Any other `http` or `https` link, github.com repositories included | The browser |
| A `hermes://` link that Hermes can't open | An error in the frontmost window |

Hermes sends a github.com path with two parts to the browser, because the path
can be a page such as `/settings/tokens` as well as a repository such as
`/octo/app`.

### The browser

The "Open web pages in" setting in Settings > General picks the app that opens
every web page from Hermes:

- Open on GitHub
- check details
- Markdown links
- relay pages
- web links that `LinkRoute` sends to the browser

It defaults to the system's default browser. If the default browser is a link
router, the router sends a pull request's GitHub page straight back to Hermes.
Users with a router pick a real browser in this setting.

`WindowRoot` and `SettingsView` set SwiftUI's `openURL` to
`AppStore.openURLAction`, so views in every target use the setting.

Hermes records the last link it sent to the browser. If the same link arrives
again within 5 seconds, Hermes assumes a router sent it back. Instead of
opening the link, Hermes shows an error that asks the user to pick a browser
under "Open web pages in".

## Relay links

Three links belong to the [relay](relay.md), not to a place in a window. Their
host has a dot, which a GitHub login cannot have, so none reads as
`hermes://owner/repo`.

| Link | Meaning |
|---|---|
| `hermes://relay.setup?code=…&state=…` | GitHub's redirect after an owner creates a tenant's App |
| `hermes://relay.session?tenant=…&grant=…&state=…` | The relay's redirect after a member signs in |
| `hermes://relay.join?server=…&tenant=…` | An invitation to a tenant |

`RelayLink` (GitHubKit) reads them, and `RelayTenant.joinLink` writes the
invitation. A tenant's ID is 32 lowercase hex characters, and its server is an
`https` URL, or `http` on `localhost` or `127.0.0.1` for a relay run on this
Mac.

`AppStore.open(_:)` takes a relay link before it tries a place.

- A setup link finishes the setup that is waiting for it.
- A session link finishes the sign-in that is waiting for it.
- A join link asks, in an alert that names the server, whether to join. The
  link can come from anyone, so nothing is sent to the server before the user
  agrees.

A setup or session link whose `state` is not one Hermes sent is refused. The iOS
app asks the same question about a join link, and shows an alert for a setup or
session link. During a sign-in, the app's browser sheet receives the session
link instead.
[relay-client.md](relay-client.md) has each flow.

## Windows

A link opens in the frontmost window. A link that ends in `?window=new` opens
in a window of its own, and so does a link that arrives when no window is up.
The app delegate takes every link (`AppStore.open(_:)`), and the window group
handles none itself, so SwiftUI makes no window of its own for a link.

Hermes keeps running after its last window closes, so a link opens a new
window with the account already loaded. When a link launches Hermes, macOS
doesn't open a window, and only a view or a menu command can open one. The
menu commands can open a window before any window is up, so they pass their
`openWindow` action to the store. The store then opens every link that arrived
before it.

When macOS does not restore windows, because "Close windows when quitting an
application" is on, the first window of a launch opens on the account and
place of the window used last. Hermes saves that place as a `hermes://` link
whenever the key window moves. Hermes also activates itself when it finishes
launching, since an app started by `open` from a background process can stay
behind other windows.

## Accounts

When the link's owner is the viewer or one of their organizations, Hermes
switches to that account first. Any other owner opens in the current account,
loaded from GitHub the way ⌘K loads an item outside the lists. A link that
arrives while Hermes starts waits for the accounts to load.

## iPhone and iPad

The iOS app opens the same links, and its share extension turns a github.com
link into a `hermes://` link. A link to a pull request's file, line, or review
comment opens the changed files at that place. For a link to a comment on the
conversation, the app shows the page of the pull request or issue and doesn't
scroll to the comment. A stack link opens the stack page.
[ios.md](ios.md#links) lists what each link does.

## How it works

```mermaid
graph LR
    U[hermes:// URL] --> P["DeepLink(url:)"]
    P --> A["WindowModel.open(link)"]
    A -->|owner is an account| S["select(account)"]
    A -->|stack| R["GET /repos/…/stacks/N"] --> O
    A --> O["open(ItemKey)"]
    O -->|comment| C["commentToShow → conversation scrolls"]
    O -->|thread, file, line| D["diffTarget → DiffModel.pendingTarget"]
```

- `DeepLink` (GitHubKit) parses the link. It reads `https://github.com` URLs
  too.
- The conversation and issue views take `WindowModel.commentToShow` once their
  comments load.
- The diff takes `WindowModel.diffTarget` as `DiffModel.pendingTarget`. A thread
  link waits until the threads load, since they come after the diff.
- The scheme is registered in `Resources/Info.plist` (`CFBundleURLTypes`).

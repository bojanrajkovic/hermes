# The relay, from Hermes

The [relay](relay.md) is a server that passes a GitHub App's webhook
deliveries on to the people who can see the repository. This page covers the
Hermes side: setting up a tenant, joining one, the connection, and what
Hermes does with an event. [relay-privacy.md](relay-privacy.md) says what the
relay's operator can and cannot see.

A **tenant** is one GitHub account's place on a relay: the server's URL and a
tenant ID of 32 lowercase hex characters (`RelayTenant`). The hosted relay is
`RelayTenant.defaultServer`.

The iPhone and iPad app joins tenants too. This page describes the Mac app, and
[On iPhone and iPad](#on-iphone-and-ipad) says what differs.

## Tenants on this Mac

`Relays` (in `StateKit`, `AppStore.relays` on the Mac) holds a list of
`RelayMembership` values and saves it with the other settings. A membership is
a tenant, plus the account and App slug when this user set the tenant up. It also
records the login of the user who joined the tenant or set it up. On the Mac,
that's the `gh` user. Hermes stores the login only on the device. The iOS app
reads it when [a user signs out](#on-iphone-and-ipad). The Mac app has no
sign-out, so it doesn't use the login.

A user can have several memberships: one for their own account and one for each
organization, each with its own App and possibly its own server. Each has its
own refresh token and its own connection. The minus button on a tenant's row
in Settings removes it from this Mac and deletes its refresh token. The App
stays on GitHub.

A tenant's row in Settings shows whose it is, what its connection is doing,
when it last sent an event, and its server with the commit that server's
relay reports at `/version`. "Connected" means the relay accepted the sign-in
and the WebSocket is open. "Last event 2 minutes ago" means events arrive.
A tenant that stays "Connected" with "No events since connecting" while its
repositories change has a problem upstream: the App isn't installed on them,
or GitHub isn't delivering. [Checking a tenant](#checking-a-tenant) has the
log commands.

## Which accounts get a tenant

A tenant belongs to one GitHub account: a person's own account or an
organization. GitHub lets a private App be installed only on the account that
owns it, so every account needs its own App and its own tenant. Nothing is
shared between two tenants.

```mermaid
graph LR
    P["you (personal account)"] --> PA["App hermes-you"] --> PT["tenant A"] --> PC["one connection"]
    O["acme (you own it)"] --> OA["App hermes-acme"] --> OT["tenant B"] --> OC["one connection"]
    M["bigco (you belong to it)"] --> MA["App hermes-bigco"] --> MT["tenant C"] --> MC["one connection"]
```

A tenant covers the repositories its App is installed on. The owner picks all
of the account's repositories or some of them on GitHub's install page. Each
person then gets events only for the covered repositories they can see.

What a user does depends on the account:

| The account | Who sets the tenant up | How this user gets it |
|---|---|---|
| The user's own | The user. "Set Up a Relay…" offers the account. | Setup adds it to this Mac. A second Mac finds it in `<login>/.github-private`, when the user published it. |
| An organization the user owns | Any owner, once. "Set Up a Relay…" offers it to each owner. | The owner who ran setup has it. Other owners and members find it in `<org>/.github-private`, or open the join link. |
| An organization the user belongs to | One of its owners. "Set Up a Relay…" does not offer it. | Found in `<org>/.github-private`, or the join link. |
| Another person's account, where the user collaborates on a repository | That person | The join link only. Hermes looks for a published tenant in the viewer's own accounts, and another person's account is not one of them. |

A personal account's repositories can already have webhook forwarders
([webhooks.md](webhooks.md)), because the user administers them. A tenant
replaces up to 20 forwarder processes and their webhooks with one connection,
and adds the repositories past the forwarders' limit.

Organizations have members and teams, so their Apps also send the events that
say someone's access changed, and the relay checks access again when one
arrives. A personal account has collaborators but no members or teams. Which
of those events GitHub sends for a personal account's App has not been tried.

## Setting up a tenant

An owner sets a tenant up once, from "Set Up a Relay…" in Settings or in
first-run setup. The sheet asks for an account (the user's own, or
an organization they own), the relay server, and an invite code from the
relay's operator.

```mermaid
sequenceDiagram
    participant H as Hermes
    participant B as Browser
    participant G as GitHub
    participant R as Relay
    H->>R: GET /version
    R-->>H: the relay's commit
    H->>B: open a page that posts the App's manifest
    B->>G: POST /organizations/acme/settings/apps/new?state=…
    Note over B,G: The owner clicks Create.
    G-->>H: hermes://relay.setup?code=…&state=…
    H->>G: POST /app-manifests/#lt;code#gt;/conversions
    G-->>H: App ID, slug, client ID, client secret, webhook secret, private key
    H->>R: PUT /tenants/#lt;tenant#gt;: invite code and the secrets
    Note over H: The owner installs the App and sends members the join link.
```

- **The relay answers first.** GitHub fixes the App's webhook and sign-in
  addresses when it creates the App. Hermes calls the server's `/version`
  before it opens GitHub, and a server that does not answer stops the setup
  there, with no App created.
- **The account owns the App.** Only its owners can read the App's webhook
  deliveries on GitHub or make it a private key. The relay's operator cannot.
- **The manifest** (`RelayAppManifest`) names the App `hermes-<login>`, cut to
  GitHub's 34 characters, which the owner can change on GitHub's page. It
  points the App's webhook at `<server>/hook/<tenant>` and its sign-in callback
  at `<server>/t/<tenant>/callback`. It asks to read pull requests, issues,
  checks, commit statuses, and members, and subscribes to the events for those.
- **GitHub takes a manifest only as a form post from a browser.** Hermes writes
  a page that posts it to the temporary directory and opens it in the default
  browser. The page holds no secret, and Hermes deletes it when the sheet
  closes.
- **`state`** is a random value Hermes sends with the manifest. A
  `hermes://relay.setup` link with any other state is refused.
- **The private key** in GitHub's answer is not read. `RelayAppCredentials`
  has no field for it. Nothing in Hermes or the relay acts as the App.
- **GitHub's code is kept while it is still good.** GitHub takes a code once,
  within an hour. When the request for the App's secrets never reaches GitHub,
  or GitHub answers with a `5xx`, the code is unused, and Try Again asks
  again. A `4xx`, or an answer Hermes cannot read, means the code is spent.
  `RelayAPI.canRedeemAgain(after:)` decides.
- **The secrets stay in memory** until the relay has them. When the relay
  refuses the invite code, the sheet asks for another and registers again,
  without a second App. After that Hermes keeps only the tenant, the account,
  and the App's slug.

The sheet ends on the two steps that are left: the App's install page on
GitHub, and a button that copies the tenant's `hermes://relay.join` link for
the members. Both also appear on the tenant's row in Settings, next to Publish
([below](#finding-a-tenant-without-a-link)). Copy Join Link is on every row.
Install… is only on the row of a tenant set up on this Mac, because the
install link needs the App's slug. The owner signs in
from that row once the App is installed, the way a member does.

## Joining and signing in

A member opens the join link, or accepts a tenant their account publishes
(below). Hermes asks whether to join the relay at that server, adds the
tenant, and starts the sign-in. The owner, and a member whose
token the relay refused, start it with Sign In on the tenant's row.

```mermaid
sequenceDiagram
    participant H as Hermes
    participant B as Browser
    participant R as Relay
    participant G as GitHub
    Note over H: make a state and a verifier
    H->>B: open #lt;server#gt;/t/#lt;tenant#gt;/login?state=…&code_challenge=…
    B->>R: GET login
    R-->>B: redirect to GitHub's authorize page for the tenant's App
    B->>G: the member authorizes
    G-->>R: callback with a code
    R-->>H: hermes://relay.session?tenant=…&grant=…&state=…
    H->>R: POST /t/#lt;tenant#gt;/session with the grant and the verifier
    R-->>H: refresh token
    H->>R: connect, then send the refresh token
```

The relay holds the App's client secret, so it makes the exchange with GitHub.
Hermes checks that the session link's `state` is one it sent for that tenant,
stores the refresh token in the Keychain, and connects. The grant is good for
ten minutes and for one use.

Each sign-in has its own `state` and its own verifier (`RelayVerifier`), which
is PKCE's code verifier: 32 random bytes in base64url, 43 characters.

- **The login address carries the challenge**, not the verifier. The challenge
  is the verifier's SHA-256 in base64url without padding.
  `RelayAPI.loginURL(for:state:verifier:)` builds the address.
- **The verifier goes in the body of the session request**, with the grant.
  The relay exchanges the grant only for the verifier that matches the
  challenge. The relay's operator can see a request's address but not its
  body, so what passes through addresses during a sign-in is not enough to
  get a token.
- **Hermes keeps the state and the verifier in memory only**, in `Relays`,
  until the session link comes back.

Removing a tenant ends its sign-in and drops its state and verifier. A session
link from before the removal is refused, and a removal while the relay is
answering keeps no token and connects nothing.

A tenant's ID names one tenant: its connection, its sign-in, and its Keychain
item all go by the ID. `RelayTenant` keeps a server's address in one form,
with a lowercase host and no trailing slash, so the same server spelled two
ways is one tenant. A join link or a published file that gives an ID this Mac
already has, on another server, is refused, and Hermes says which server has
the ID.

## Finding a tenant without a link

An owner can publish a tenant, so members need no join link. Publish commits a
file to the account's `.github-private` repository: `<org>/.github-private` for
an organization, `<login>/.github-private` for a personal account. It's on the
last page of the relay setup sheet and on the tenant's row in Settings.

For a tenant set up on this Mac, Publish commits to the App's account. For a
connected tenant joined by a link, Publish lists each account the viewer owns,
personal or organization, that owns one of the tenant's repositories. So an
owner who removed their tenant and joined it again by a link can still
publish it.

```json
{
  "server": "https://hermes-relay.services.coderinserepeat.com",
  "tenant": "0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a"
}
```

- **The repository is `.github-private`, not `.github`.** GitHub reads an
  organization's member-only files from a private repository with that name.
  A file there is hidden from people outside the account, so a stranger can't
  learn the tenant's ID and start a sign-in. The ID is still no secret:
  GitHub decides at sign-in who gets events.
- **Hermes asks first.** The alert names the repository and says that anyone
  who can see it can see the file. The file holds no secret: connecting still
  takes a sign-in through the tenant's App.
- **The commit uses the owner's `gh` token** and goes to the repository's
  default branch, replacing an older `hermes-relay.json`.
- **Hermes creates no repository.** When the account has no `.github-private`
  repository, it says so, and the join link stays the way in. When GitHub
  refuses the commit, such as on a branch that takes only pull requests,
  Hermes shows GitHub's reason.

```mermaid
sequenceDiagram
    participant O as Owner's Hermes
    participant G as GitHub
    participant M as Member's Hermes
    participant R as Relay
    O->>G: commit hermes-relay.json to #lt;account#gt;/.github-private
    Note over M: At launch, for each of the user's accounts
    M->>G: GET /repos/#lt;account#gt;/.github-private/contents/hermes-relay.json
    G-->>M: the server and the tenant ID
    Note over M: "#lt;Account#gt; has a relay. Connect?"
    M->>R: sign in through the tenant's App, then connect
```

On a member's Mac, once a launch, after the first window loads,
`AppStore.discoverRelays()` reads
`GET /repos/<account>/.github-private/contents/hermes-relay.json` for each of the
viewer's accounts, with the user's token. A `404` means the account publishes
no relay. When the file names a tenant this Mac does not use, Hermes asks
"<Account> has a relay. Connect?" in the alert a join link uses, and runs the
same sign-in. The file can be written by anyone who can write to the
repository, so it is read like a join link: the tenant must pass
`RelayTenant`'s checks, and the alert names the server.

Hermes reads the files again when the user joins a tenant by a link, without
asking about what it finds. An owner can publish a tenant after a member's
Hermes launched, and the tenant's row in Settings is titled with the account
that publishes it.

The alert's other button is Not Now. Hermes remembers a tenant the user turned
down and does not ask about it again. The relay section of Settings lists
every published tenant this Mac does not use, from the same lookup, with the
account, the server, and a Connect button that runs the sign-in. A published
tenant whose ID this Mac has on another server is listed with the reason it
was refused and no button.

## On iPhone and iPad

The iOS app joins tenants but doesn't set them up or publish them. It uses the
same `Relays` as the Mac app. `RelaysModel` in `MobileShell` does the iOS work.
It looks up the tenants, asks whether to join them, shows the browser sheet, and
closes the connections in the background. All signed-in users share the tenants.
The connections close when nobody is signed in.

**Joining.** At launch, and after a sign-in, `RelaysModel.discover(for:)` reads
the published tenants of every signed-in user's accounts. If GitHub doesn't
answer, the app tries again the next time it comes to the front. For each tenant
that it finds, the app asks once: "Join the relay for \<account\>?" If the user
taps Not Now, `Relays.nextOffer` skips that tenant from then on.

The app asks the same question about a `hermes://relay.join` link. If none of
the user's accounts publish the tenant, the question shows the server's host
instead of an account. The message below the question always includes the host,
because anyone can send a link or publish a file.

**Signing in.** The sign-in page opens in an `ASWebAuthenticationSession`, a
browser sheet inside the app. The sheet receives the relay's redirect to
`hermes://relay.session`. The app shows an alert for a session link that arrives
any other way, and for every setup link.

**The Relays sheet.** Relays… in the account menu opens the sheet. It has a row
for each tenant that the device uses, and a row with a Join button for each
published tenant that it doesn't use. Remove deletes the tenant's refresh token
from the device, and the app doesn't ask about that tenant again.
`RelayStatus` turns a tenant's state into the row's text:

| State | The row | Badge on the avatar |
|---|---|---|
| Connected | The number of repositories | No |
| Connecting, or waiting to connect again | "Connecting…" or "Reconnecting…" | No |
| Signed out | "Sign in to get live updates.", or the error from the last sign-in, with a Sign In button | Yes |
| Gone from the relay | A message that the account is no longer on the relay, or the error from the last sign-in, with a Sign In button | Yes |

**Signing out.** When a user picks Sign Out in the account menu, the app forgets
the tenants that the user joined. `RelayMembership.joinedBy` stores the user's
login. `Relays.memberships(_:toForgetAfterSignOutOf:stillSignedIn:)` returns the
memberships to forget:

| After the sign-out | Tenants that the app forgets |
|---|---|
| Another user is signed in | The ones that the signed-out user joined |
| Nobody is signed in | All of them, including those with no recorded user |

After Remove, the app doesn't ask about a published tenant again. After a
sign-out, the app asks about the tenant again when a signed-in user's account
publishes it. When GitHub ends a sign-in, the app keeps the tenants, because the user didn't
choose to sign out.

**In the background.** iOS suspends the app and its sockets in the background,
so the app closes the connections first. A connection that is still waiting for
its session stays open until the session arrives, because the relay may have
spent the refresh token already. The app asks iOS for background time to
receive the session. If iOS ends that time first, the app closes the connection, and the
user may have to sign in again.

```mermaid
stateDiagram-v2
    state "Connections open" as Open
    state "Waiting for a session" as Finishing
    state "Connections closed" as Closed
    Open --> Closed: background, every tenant has its session
    Open --> Finishing: background, a tenant is still connecting
    Finishing --> Closed: the session arrives, or iOS ends the background time
    Finishing --> Open: foreground
    Closed --> Open: foreground
```

When the app comes back, `Relays.resume()` connects every tenant at once,
including a tenant that was waiting to retry. The app also reloads the selected
owner's lists, because it missed any events sent while it was disconnected. Like
the Mac app, it drops events for owners whose lists aren't showing.

While the app is closed, a relay can still reach it with
[notifications](notifications.md).

## Relay servers

Every tenant names its server, and Hermes has no setting for one relay to use
everywhere. Tenants on different servers work side by side.

```mermaid
graph LR
    S["Setup sheet: the server field"] --> A["The App's webhook and<br/>sign-in addresses, on GitHub"]
    S --> J["The join link"]
    S --> F["hermes-relay.json in<br/>#lt;account#gt;/.github-private"]
    J --> M["A member's Hermes"]
    F --> M
    M -->|signs in and connects| R["That server"]
    A -->|deliveries| R
```

- **The owner picks the server at setup.** The sheet's server field starts as
  the hosted relay, `RelayTenant.defaultServer`. An owner who runs their own
  relay ([relay.md](relay.md#running-your-own-relay)) enters its address
  there, with an invite code from that relay's operator.
- **The address must be `https`.** `RelayTenant` also reads `http` for
  `localhost` and `127.0.0.1`, for a relay run on this Mac.
- **GitHub fixes the server in the App.** The App's webhook address and
  sign-in callback are the server's, set when GitHub creates the App. Hermes
  has no way to move a tenant to another server. A new server means setting up
  a new tenant, which creates a new App.
- **Members never choose a server.** The join link and the published file
  carry it. The alert that asks whether to join names the server's host, and
  the tenant's row in Settings shows the server and the commit its relay
  reports.
- **A tenant's ID belongs to one server.** A link or a published file that
  names an ID this Mac has on another server is refused.

The published file is how a custom server reaches an organization's members
without anyone typing an address: the owner publishes once, and each member's
Hermes offers the relay at that server.

## Calls

`RelayAPI` makes the relay's HTTP calls.

| Call | Request | Answers |
|---|---|---|
| `version(of:)` | `GET /version` | The commit the relay was built from |
| `register(_:as:)` | `PUT /tenants/<tenant>` with an invite code and the App's ID, client ID, client secret, and webhook secret | `403` is `RelayError.inviteRefused`, `409` is `.alreadyRegistered` |
| `refreshToken(grant:verifier:for:)` | `POST /t/<tenant>/session` with the grant from a `hermes://relay.session` link and the sign-in's verifier | The member's refresh token. `403` is `.grantRefused` |
| `redeemManifest(code:)` | `POST https://api.github.com/app-manifests/<code>/conversions`, with no sign-in | The App's ID, slug, and secrets. Any status but `201` is `GitHubError.http`, and a response Hermes can't decode is `GitHubError.decoding` |

For the relay's calls, any other status is `RelayError.unexpected`.

## The connection

`RelayConnection` is one WebSocket to `wss://<server>/t/<tenant>/connect`. The
connection request carries no token. As soon as the socket is open, Hermes
sends the hello, one text frame with the member's refresh token:

```json
{"type": "hello", "refreshToken": "<refresh token>", "organization": "acme"}
```

The relay's operator can see a request's address and headers but not a
WebSocket's messages, so the token goes in a message.

`organization` is the login of the organization the tenant belongs to, and is
left out when Hermes knows none. The relay keeps no record of a tenant's
account. When a member can see no repository, it names this organization to
GitHub to ask whether the member belongs to it: a member whose access is still
being granted keeps the connection, and someone outside the organization is
closed with `4003`. [relay.md](relay.md) has the relay's side.

`RelayMembership.organization` holds it. Hermes knows it from three places:

| How this Mac got the tenant | Organization |
|---|---|
| Setup, for an organization | That organization. |
| Setup, for the user's own account | None. A personal account has no members to ask about. |
| Found in an organization's `.github-private` | That organization. |
| A join link | None at first, because a link names no account. It is filled in when Hermes finds the tenant published by an organization, which it checks after the join and at each launch. |

On iPhone and iPad, the hello can also have a `push` part, which asks the relay
for notifications. See
[notifications.md](notifications.md#registering-with-a-relay). On the Mac, the
hello can have a `notify` part, which asks the relay to send a reason with each
event that should notify the user. See [notifications.md](notifications.md#asking-a-relay-for-reasons).

```mermaid
sequenceDiagram
    participant H as Hermes
    participant R as Relay
    H->>R: connect
    H->>R: hello: refresh token
    R-->>H: session: new refresh token, expiry, repositories
    loop each delivery in a repository the member can see
        R-->>H: event: name, delivery ID, payload
    end
    R-->>H: close 4001
    H->>R: connect again, hello with the new token
```

The relay answers the hello with a `RelaySession`. Its refresh token replaces
the one in the hello, which no longer works. Its repositories are the ones
the member can see through the tenant's App. Its `push` flag says whether the
relay can send notifications, and its `notify` flag says whether the relay can
send reasons with its events. Each later message is a
`RelayEvent`: GitHub's name for the event, the delivery's ID, the payload
as GitHub sent it, and the reason to notify the user, if there is one. A frame of any other shape is skipped.

A connection reports through one stream, `RelayConnection.events`: its
messages, then its ending, in the order they happened. `Relays` reads the
stream in one task. The relay can send a session and close in the same
instant, and the session's token has to be in the Keychain before the ending
starts the next connection.

The connection pings the relay every 30 seconds. A Mac that slept or changed
networks can hold a dead connection that reports nothing until something is
sent on it.

When a connection ends, `RelayConnection.ending(closeCode:status:error:)` says
why:

| The relay sent | Ending | What it means |
|---|---|---|
| Close code `4001` | `recheck` | The relay checks access again after 8 hours and after a membership change. Connect again at once. |
| Close code `4003` | `unauthorized` | GitHub refused the refresh token, replaced it and then failed to list the repositories, or said the member is outside the organization the hello named. The relay also sends `4003` when no hello arrives within 60 seconds, when the first message isn't a valid hello, and when its check with GitHub takes more than 5 minutes. The member signs in again. |
| Close code `4004`, or `404` to the connection request | `gone` | The tenant's App was uninstalled. |
| Close code `1011` | `failed` | The relay could not reach GitHub. It did not use the refresh token, so Hermes keeps it. Connect again after a wait. |
| Anything else | `failed` | The network dropped or the relay failed. Connect again after a wait. |

A hello that can't be sent closes the connection, which ends as `failed`.

`Relays.next(after:failures:ran:)` turns an ending into what the tenant does:

- **`recheck`** connects again at once. One that comes within 5 seconds of
  connecting waits like a failure, so a relay that keeps asking is not
  answered in a tight loop.
- **`unauthorized`** deletes the refresh token. The row shows Sign In.
- **`gone`** deletes the refresh token and stops. The row says the relay no
  longer has the tenant, and still says so after a relaunch, until the user
  removes the tenant or signs in to it again.
- **`failed`** waits as a forwarder does: 30 seconds, doubling to 30 minutes,
  and from 30 seconds again after a connection that held for 5 minutes,
  whatever ended it.

`Relays.sync()` connects each tenant that has a refresh token and no
connection. It runs at launch and every 15 seconds with the forwarders.

The relay spends the refresh token when it hands it to GitHub, and sends the
new one in the session message. A connection that drops between those two leaves
Hermes with a spent token. The relay closes the next connection with `4003`,
and the member signs in again.

## Events

Each event goes to `WebhookUpdates` in `StateKit`, as a forwarder's delivery
does ([webhooks.md](webhooks.md)): Hermes finds the pull request the event
names, or the one whose head commit a status or a check is on, applies the
fields the payload carries, and loads the pull request when the event changed
more than that.

A relay's event also has GitHub's name for it, which says what part of the
pull request changed. When the event's payload can't be applied, Hermes loads
that part, while a screen shows it, ahead of the store's 10-second polling:

| Events | Reloads |
|---|---|
| `pull_request_review_comment`, `pull_request_review_thread` | The pull request's detail, which holds the review threads |
| `check_run`, `check_suite`, `status` | The head commit's checks |
| Any other | The pull request's detail |

GitHub sends a `repository` event when a repository is renamed, deleted,
archived, or transferred. Hermes refreshes the account for that event and
reloads the account's repository list in the same refresh, ahead of the usual
10-minute reload. `reloadsRepositories(event:)` checks for the event name.

The relay can't forward a new repository's `created` event, because no session
lists the repository yet. Instead, it closes every socket with code `4001`. Each
client reconnects, and the relay sends a session message that lists the
repositories GitHub lets the member see. When the list differs from the list in
the tenant's last session, `Relays.owners(changedFrom:to:)` returns the
accounts that own the repositories that changed. Hermes reloads each account's
repository list on that account's next refresh. Hermes keeps the last list in
memory, so it starts comparing at the second session after each launch.

What Hermes loads, it loads from GitHub with the user's own `gh` token.

Three rules keep a relay's volume from becoming requests:

- **An event in an account no window shows is dropped.** A relay sends events
  for every repository the member can see.
- **A burst loads each thing twice, not once per event.** A CI run sends
  two events per job. `EventBursts` loads on the first event, and turns the
  events that arrive during that load and the 5 seconds after into one more.
  The pull request's record, its detail, and its checks each have their own
  burst.
- **Events about nothing Hermes holds share the account's loads the same
  way.** A status or a check on a commit that is no held pull request's head
  loads the account, and a busy branch sends many.

A repository that a connected tenant covers gets no webhook forwarder.
`Forwarders.targets` leaves those out.

## Checking a tenant

Hermes logs the relay under the subsystem `com.coderinserepeat.hermes`,
category `relay`:

| Message | Level |
|---|---|
| `registered a tenant for <account>`: the relay accepted a new tenant | notice |
| `connecting to tenant <id>` | notice |
| `tenant <id> covers N repositories`: the relay accepted the sign-in | notice |
| `tenant <id> ended: <reason>` | notice |
| `the Keychain refused the token of tenant <id>`: the new refresh token wasn't saved | error |
| `relay event <name> for <owner/repo>`, one per event | info |
| `relay event <name> names no repository` | info |

`<id>` is the first 8 characters of the tenant ID.

macOS keeps notice messages, so `log show` finds a tenant's connections after
the fact. It keeps info messages only in memory, so watch events live:

```bash
log stream --level info --style compact --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "relay"'
```

To keep the event lines too, raise the subsystem's persisted level once. It
holds until reset, and the unified log's size cap still applies:

```bash
sudo log config --subsystem com.coderinserepeat.hermes --mode "level:debug,persist:debug"
```

## The refresh token

`RelayKeychain` keeps one refresh token per tenant as a generic password in the
Keychain, under the service `com.coderinserepeat.hermes.relay`. On iOS, a
session can arrive just after the device locks, so the app can read and write
the item while the device is locked. After a restart, the app can't use the item
until the user unlocks the device. The item never moves to another device,
because the token works only once and two devices can't share one token.

The token lets the relay read, for eight hours at a time, what both the member
and the tenant's App can read, so it does not belong in the settings file.

The relay sends a new refresh token on every connection. `RelayKeychain`
updates the item in place, so the item's access list stays the same. Deleting
and re-adding the item would reset the access list to only the app that added
it. An app you allowed with Always Allow then stays allowed, however many times
it reconnects.

The Keychain identifies an app by its signature. Each debug build signed ad hoc
has a different signature, so macOS asks for the Keychain password the first
time each new build reads the token. To stop the prompts, set `DEV_IDENTITY` to
the release's Developer ID, and `make build` signs debug builds with it:

```sh
export DEV_IDENTITY="Developer ID Application: Your Name (TEAMID)"
```

Every build signed with that identity satisfies the release app's designated
requirement (same team ID and bundle ID), so the Keychain treats all of them as
the same app.

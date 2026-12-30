# The relay

The relay is a Cloudflare Worker in [`relay/`](../relay). It runs at
`https://hermes-relay.services.coderinserepeat.com`. Registering a tenant takes an
invite code from the relay's operator.
[relay-client.md](relay-client.md) describes Hermes's side.

```mermaid
graph LR
    G[GitHub] -->|"POST /hook/#lt;tenant#gt;"| W[Relay Worker]
    W --> T1["Durable Object<br/>tenant A"]
    W --> T2["Durable Object<br/>tenant B"]
    T1 -->|WebSocket| M1["A member's Hermes"]
    T1 -->|WebSocket| M2["Another member's Hermes"]
    T2 -->|WebSocket| M3["A member's Hermes"]
    T2 -->|push| A[Apple] --> P1["A member's phone"]
```

The Worker takes each request and hands it to the Durable Object of the tenant
the address names. That object checks the delivery and sends it down the open
sockets of the members who can see its repository. It also sends
[notifications](#notifications) through Apple to the phones that asked for them.
[relay-privacy.md](relay-privacy.md) says what the relay's operator can and
cannot see.

## Tenants

A tenant is a GitHub account whose owner registered a GitHub App of their own
with the relay. The owner's client picks the tenant's ID: 32 lowercase hex
characters.

Each tenant is one Durable Object, named by the tenant's ID. The relay keeps no
list of tenants. A tenant's Durable Object stores four things:

- Its registration: the invite code it used up and the App's ID, client ID,
  client secret, and webhook secret.
- For each open socket, the IDs of the repositories that socket's user can see.
  They are deleted when the socket closes. Each connect and each alarm also
  deletes the IDs of any session that has no open socket, because a socket that
  ends when the Durable Object shuts down may never report its close.
- A row for each phone that asked for notifications, described under
  [What the relay stores for each phone](#what-the-relay-stores-for-each-phone).
- The token it last signed for Apple, which it reuses for 50 minutes.

A person in several organizations uses one tenant per organization, each with
its own sign-in and its own socket.

## Requests

| Request | Response |
|---|---|
| `GET /version` | `200 {"commit": "<sha>"}`: the commit the running Worker was built from. A local run reports `dev`. |
| `POST /invites` | Makes an invite code, for the operator. See [Invite codes](#invite-codes). |
| `PUT /tenants/<tenant>` | Registers a tenant. See below. |
| `POST /hook/<tenant>` | Takes a webhook delivery from GitHub. See below. |
| `GET /t/<tenant>/login?state=<s>&code_challenge=<c>` | Redirects the browser to GitHub's sign-in page for the tenant's App. |
| `GET /t/<tenant>/callback` | Where GitHub sends the browser after sign-in. Redirects to a `hermes://relay.session` link. |
| `POST /t/<tenant>/session` | Trades a sign-in grant for the user's refresh token. See below. |
| `GET /t/<tenant>/connect` | Opens a WebSocket for a signed-in user. See below. |

A path with a malformed tenant ID answers `404`. A request the relay fails to
handle, such as one that needs GitHub while GitHub is down, answers `500` with
no body. The relay prints nothing about it. The only lines the relay prints are
about [pushes that failed](#sending).

### Registering a tenant

The body is JSON:

```json
{
  "invite": "an invite code",
  "appID": 123456,
  "clientID": "Iv1.0123456789abcdef",
  "clientSecret": "…",
  "webhookSecret": "…"
}
```

| Status | Meaning |
|---|---|
| `201` | The registration is stored. |
| `400` | The body is not a registration. |
| `403` | The relay never issued the invite code, or it has been used. Nothing is stored. |
| `409` | The tenant is registered with different values. |

A tenant registers once, so someone who learns a tenant's ID can't replace its
credentials. Sending the stored registration again answers `201`, so a client
whose first request succeeded but whose connection dropped can retry.

A tenant's first registration uses its invite code up. A `400` or a `409`
leaves the code unused.

### Webhook deliveries

A tenant's GitHub App sends its webhooks to `POST /hook/<tenant>`. The relay
checks the `X-Hub-Signature-256` header against the tenant's webhook secret,
using [`@octokit/webhooks-methods`](https://github.com/octokit/webhooks-methods.js).

| Status | Meaning |
|---|---|
| `202` | The delivery is genuine. |
| `401` | The signature is missing or wrong. |
| `404` | No tenant with this ID is registered. |

To route a genuine delivery to sockets, the relay reads three things: the
`X-GitHub-Event` header, the payload's `action`, and `repository.id`.
`classifyDelivery` in `delivery.ts` turns them into one of four actions:

| Delivery | Action |
|---|---|
| `installation` with action `deleted` (the App was uninstalled) | Close every socket with code `4004` and delete everything the tenant stored. Its ID is unknown afterwards. |
| `repository` (created, deleted, renamed, archived, transferred, and so on) | Send it to the sockets whose user can see that repository, so Hermes reloads the account's repository list. Then close every socket with code `4001`, as for the access events in the next row. A new repository isn't in any user's list yet, so its `created` event only closes the sockets. |
| `installation_repositories`, `member`, `membership`, `organization`, `team`, `team_add` | Someone's access may have changed. Close every socket with code `4001`, so each client reconnects and is checked again. This skips sockets that haven't sent their hello, because they have no repository list yet, and sockets waiting on GitHub, described under [Connecting](#connecting). |
| Any other event that names a repository | Send it to the sockets whose user can see that repository. |
| Anything else | Ignored. |

A forwarded delivery is one text message:

```json
{
  "type": "event",
  "event": "pull_request",
  "delivery": "<the X-GitHub-Delivery header>",
  "payload": { "…": "GitHub's payload" }
}
```

The payload is the request body, byte for byte. The relay does not re-encode
it.

For a client that asked for reasons, the relay can add one more field, `notify`,
before `payload`.
[Notification reasons for a connected client](#notification-reasons-for-a-connected-client)
describes it.

When a phone or a connected client asked for notifications, the relay reads
more of the payload to decide who to notify.
[Who gets a notification](#who-gets-a-notification) lists the deliveries and the
people.

The relay stores nothing from a delivery. If a delivery arrives while a user's
socket is closed, the relay doesn't send it when the user reconnects.

### Signing in

A user signs in through the tenant's own GitHub App, so the token GitHub issues
can read only what both the App and the user can.

```mermaid
sequenceDiagram
    participant H as Hermes
    participant B as Browser
    participant R as Relay
    participant GH as GitHub
    Note over H: Make a verifier. Its SHA-256 is the challenge.
    H->>B: open /t/#lt;tenant#gt;/login?state=s&code_challenge=c
    B->>R: GET /t/#lt;tenant#gt;/login?state=s&code_challenge=c
    R-->>B: 302 to GitHub's authorize page, with the challenge
    B->>GH: sign in and authorize the App
    GH-->>B: 302 /t/#lt;tenant#gt;/callback?code=g&state=s
    B->>R: GET /t/#lt;tenant#gt;/callback?code=g&state=s
    R-->>B: 302 hermes://relay.session?tenant=…&grant=g&state=s
    B->>H: open the link
    H->>R: POST /t/#lt;tenant#gt;/session with the grant and the verifier
    R->>GH: exchange the code, with the client secret and the verifier
    GH-->>R: access token, refresh token
    R-->>H: {"refreshToken": "…"}
```

The grant is GitHub's own code, passed through unchanged, so the relay holds
nothing between the browser's sign-in and the client's request. GitHub accepts
a code once, for ten minutes. The relay returns the refresh token and discards
the access token.

The sign-in uses PKCE. Hermes makes a random verifier and sends only its
SHA-256, the challenge, with the sign-in. GitHub issues a token for the code
only to a request that also carries the verifier. The code passes through the
relay's address, where Cloudflare can show it to the relay's operator. The
verifier travels only in the body of the session request, which Cloudflare
does not show, so the code alone is worth nothing.

`GET /t/<tenant>/login` answers `400` without a `code_challenge` of 43
base64url characters.

`POST /t/<tenant>/session` takes `{"grant": "<code>", "verifier": "<verifier>"}`:

| Status | Meaning |
|---|---|
| `200` | `{"refreshToken": "<token>"}` |
| `400` | The body has no grant, or no verifier of 43 to 128 characters. |
| `403` | GitHub refused the code or the verifier, or the App's user tokens don't expire. |
| `404` | No tenant with this ID is registered. |
| `500` | GitHub could not be reached. The code may still be good. |

The App must have "Expire user authorization tokens" on, which is GitHub's
default. With it off GitHub issues no refresh token. Octokit's
`exchangeWebFlowCode` takes no verifier, so the exchange is one call with
[`@octokit/request`](https://github.com/octokit/request.js).

### Connecting

The client opens a WebSocket at `GET /t/<tenant>/connect`. The request carries
no token.

| Status | Meaning |
|---|---|
| `101` | The socket is open. |
| `404` | No tenant with this ID is registered. |
| `426` | The request is not a WebSocket upgrade. |

The client's first message says who it is:

```json
{ "type": "hello", "refreshToken": "<the refresh token>", "organization": "acme" }
```

The token is in a message and not a header because Cloudflare can show a
Worker's operator each request's headers, and never what a socket carries.

`organization` is optional: the login of the organization the client believes
the tenant belongs to. The relay keeps no record of which account a tenant
belongs to, and it does not store this value or trust it. It uses it in one
question to GitHub, described below.

A phone that wants notifications adds a `push` part, described under
[Asking for notifications](#asking-for-notifications).

```mermaid
stateDiagram-v2
    [*] --> awaitingHello: socket opens
    awaitingHello --> authorizing: hello
    awaitingHello --> [*]: 60 seconds pass, or the message is not a hello (4003)
    awaitingHello --> [*]: tenant gone (4004)
    authorizing --> open: GitHub answers, session sent
    authorizing --> [*]: GitHub refuses the token, says the user is outside the organization, fails to list after replacing the token, or takes more than 5 minutes (4003)
    authorizing --> [*]: GitHub can't be reached for the refresh (1011)
    authorizing --> [*]: tenant gone while waiting on GitHub (4004)
    open --> [*]: 8 hours pass, or access changed (4001)
    open --> [*]: tenant gone (4004)
```

When the hello arrives, the relay:

1. Uses the refresh token. GitHub answers with an access token and a new
   refresh token, and the old one stops working.
2. Lists the repositories the user can see through the tenant's App, with
   `GET /user/installations` and
   `GET /user/installations/{id}/repositories`. It reads at most 4,000.
3. When the list is empty and the hello names an organization, asks GitHub
   whether the user belongs to it, with `GET /user/memberships/orgs/{org}`.
4. Stores those repositories' IDs under the socket's session ID and discards
   the access token.

Step 3 tells two people apart who both see no repository. A member whose
access is still being granted keeps the socket, and gets the repositories
when the grant's delivery makes every socket reconnect. Someone GitHub calls
"not affiliated" with the organization, a `404`, is closed with `4003` and
gets no new refresh token, so Hermes stops reconnecting.

| GitHub's answer | The relay |
|---|---|
| A membership, active or pending | Opens the session with an empty list. |
| `404` | Closes with `4003`. |
| Any other refusal, or no answer | Opens the session with an empty list. Only a `404` says the user is outside. |

The client's word is enough because the token belongs to the tenant's App,
which is installed on one account. GitHub answers this question only for an
organization the App is installed on, so naming another organization gets a
refusal, not a membership. And the answer decides only whether an empty
socket stays open: forwarding still needs the repository in the user's list.
A personal account has no memberships, so Hermes names none for one.

Then it sends the session:

```json
{
  "type": "session",
  "refreshToken": "<the new refresh token>",
  "expiresAt": 1794000000,
  "repositories": ["acme/site", "acme/api"],
  "push": true,
  "notify": true
}
```

`push` is `true` when the operator has set an Apple push key, which the relay
needs to send notifications.

`notify` is `true` unless the hello asked for reasons and the relay's
`GET /user` request to GitHub failed.

The relay reads one message from a socket. Anything the client sends after
its hello is ignored.

A delivery can arrive while the relay is waiting on GitHub in steps 1 and 2.
The relay leaves that socket open, because its refresh token is already spent
and the client needs the new one:

- If the delivery deleted the tenant, the socket closes with code `4004` and
  gets no session.
- If it closed every open socket because someone's access changed, the list
  just read may be out of date. The relay sends the session so the client gets
  its new refresh token, stores nothing from the hello, and closes the socket
  with code `4001`.

The client must store the new refresh token at once. If the connection drops
before the session arrives, the client holds a spent token, and the user has
to sign in again. The user also signs in again when the repository listing
fails after GitHub has replaced the token. The relay closes with `4003`,
because the client's old token no longer works.

A socket stays open for eight hours. Then the relay closes it with code `4001`,
and the client reconnects, so the user's access is checked again. An alarm on
the Durable Object fires when the oldest socket runs out. A Durable Object has
only one alarm, so the relay also uses it for held-back silent pushes and
expired phone rows. It sets the alarm to the earliest of those times.

| Close code | Meaning |
|---|---|
| `1011` | GitHub could not be reached for the refresh. The refresh token was not used, so the client keeps it and tries again. |
| `4001` | Reconnect now. The eight hours ran out, or a delivery said someone's access changed. |
| `4003` | Sign in again. GitHub refused the refresh token, GitHub replaced the token and then failed to list the repositories, GitHub said the user is outside the organization the hello named, GitHub took more than 5 minutes to answer, the first message was not a hello, or none came within 60 seconds. |
| `4004` | Stop. The App was uninstalled. |

The sockets use the WebSocket Hibernation API, so an idle tenant is not kept in
memory. That is why each socket's state and the repository IDs are in storage
and not in fields.

## Notifications

A notification contains IDs and a fixed title such as "New comment". The phone
loads the pull request from GitHub with its user's own token and writes the
text itself, so Apple never receives the pull request's title, a name, or a
comment.

```mermaid
sequenceDiagram
    participant G as GitHub
    participant R as Relay
    participant A as Apple
    participant P as Phone
    P->>R: hello, with a device token, team hashes, and reasons
    R->>G: who is this user?
    G-->>R: ID and login
    Note over R: Store one row for the phone, with hashes of both.
    G->>R: a webhook delivery
    Note over R: Hash the IDs and logins in it and compare them with the rows.
    R->>A: repository ID, number, reason, and a fixed title
    A->>P: notification
    P->>G: load the pull request
    G-->>P: title, author, comment
    Note over P: Replace the fixed title with the real text.
```

### Asking for notifications

The `push` part of a hello:

```json
{
  "token": "<Apple's device token, in hex>",
  "environment": "production",
  "teams": ["<SHA-256 of team:acme/reviewers, in hex>"],
  "ignored": ["<SHA-256 of repository:acme/site, in hex>"],
  "reasons": ["review_requested", "mention", "ready_to_merge"]
}
```

- `environment` says which of Apple's servers issued the token, `production` or
  `sandbox`.
- `teams` contains a hash for each of the user's teams. The phone computes each
  hash from `team:<organization>/<slug>`, lowercased. The relay can't check that
  the user is in those teams.
- `ignored` contains a hash for each repository on the user's ignore list. The
  phone computes each hash from `repository:<owner>/<name>`, lowercased. The
  relay skips the phone when a delivery comes from one of those repositories,
  because a phone can't discard a notification that Apple delivers.
- `reasons` lists what to notify about. The relay ignores reasons that it
  doesn't recognize. An empty list deletes the phone's row.

The relay ignores a `push` part with a missing or malformed field, and opens the
session as usual. A hello without a `push` part doesn't change the stored rows.
A phone changes its reasons by reconnecting with a new hello.

The relay sends `GET /user` to GitHub to find out who the user is. If that
request fails, the relay still opens the session and leaves the phone's row
unchanged.

### What the relay stores for each phone

Each phone has one row, keyed by its device token. A new hello replaces it.

| Column | Value |
|---|---|
| Device token | Apple's address for the app on this phone. |
| Environment | `production` or `sandbox`. |
| User | SHA-256 of `user:<GitHub user ID>`. |
| Login | SHA-256 of `login:<GitHub login>`, lowercased. |
| Teams | The team hashes that the phone sent. |
| Ignored repositories | The repository hashes that the phone sent. |
| Reasons | The reasons from the phone's last hello. |
| Expiry day | 30 days after the phone's last hello. |
| Last silent push | When the relay last sent this phone a silent push. It waits 20 minutes before it sends another. |
| Silent push held back | Whether to send another silent push when the 20 minutes end. |

A row is deleted when:

- The phone sends an empty `reasons`.
- Its expiry day has passed. The alarm deletes it if no delivery comes first.
- GitHub sends an `organization` delivery (action `member_removed`) or a `member`
  delivery (action `removed`) about the row's user. A `member` delivery means
  that the user was removed from one repository. If they still belong to the
  tenant, the relay stores a new row at their phone's next hello.
- Apple says the device token no longer works.
- The tenant's App is uninstalled.

### Who gets a notification

`pushPlan` in `notify.ts` uses the event, the payload, and the stored rows to
pick the phones to notify:

| Delivery | Reason | Who |
|---|---|---|
| `pull_request`, `review_requested`, for a person | `review_requested` | The requested reviewer. |
| `pull_request`, `review_requested`, for a team | `team_review_requested` | Phones with that team's hash. |
| `pull_request_review`, `submitted` | `review` | The pull request's author. |
| `issue_comment`, `created` | `comment` | The pull request's author. A comment on an issue notifies only the people it mentions. |
| `pull_request_review_comment`, `created` | `mention` | Only the people it mentions. GitHub also sends a `pull_request_review` delivery for each diff comment, and that delivery notifies the author. |
| A new comment, a submitted review, or an opened pull request | `mention` | Each person whose `@login` appears in its text outside code and links. |
| `check_suite`, `completed`, with conclusion `failure`, `timed_out`, or `startup_failure` | `checks_failed` | The delivery's sender, who pushed the commit. For a fork's commit, GitHub sends a check suite with an empty pull request list, so the relay skips that delivery. |

The relay doesn't notify people about their own actions, except for failed
checks. It also skips a phone whose `ignored` list contains the hash of the
delivery's repository. A phone gets at most one notification per delivery. When
a comment or a review also mentions the user, the reason is `mention`.

The relay finds mentions by parsing the text as Markdown with
[`mdast-util-from-markdown`](https://github.com/syntax-tree/mdast-util-from-markdown).
It skips HTML blocks, so it misses a mention between a tag such as `<details>`
and the next blank line.

The other three reasons, `ready_to_merge`, `new_commits`, and `conflicts`, are
pull request states that the phone works out itself. A `pull_request`,
`pull_request_review`, `status`, or completed `check_suite` delivery can change
one of those states. When such a delivery arrives, the relay sends a
silent push to every phone in the tenant whose user turned on any of the three
reasons. A silent push wakes Hermes without showing a notification.

A phone gets at most one silent push every 20 minutes. If more of these
deliveries arrive during those 20 minutes, the relay sends one more silent push
when the 20 minutes end, so the phone refreshes after the last change.

### Sending

`apns.ts` posts each push to `api.push.apple.com`, or to
`api.sandbox.push.apple.com` for a `sandbox` token. A notification looks like
this:

```json
{
  "aps": {
    "alert": { "title": "New comment", "body": "Open Hermes to see it." },
    "sound": "default",
    "mutable-content": 1,
    "thread-id": "1234/56"
  },
  "hermes": {
    "repository": 1234,
    "number": 56,
    "reason": "comment",
    "comment": 789,
    "user": "<the row's user hash>"
  }
}
```

The other parts of a push:

- `sound` tells the phone to play its default notification sound.
- `mutable-content` lets the phone replace the text before it shows the
  notification. If the phone can't load the pull request, it shows the title and
  body from the push.
- One of three fields contains the ID of the comment or review that the
  notification is about. Other notifications omit all three. The fields are:
  - `comment`: a comment in the conversation.
  - `reviewComment`: a comment on the diff. It has its own field because the
    phone loads each kind of comment from a different GitHub address.
  - `review`: a review.
- The `apns-collapse-id` header is the repository, number, and reason, so a
  second comment on a pull request replaces the first one's notification.
- The `apns-expiration` header tells Apple to stop trying to deliver a
  notification after one day.

A silent push contains only
`{"aps": {"content-available": 1}, "hermes": {"user": "<hash>"}}`.

The relay uses [jose](https://github.com/panva/jose) to sign a token for Apple
with the operator's push key, and reuses the token for 50 minutes. Apple rejects a token that's more than an hour old, and rejects
pushes from a sender that signs new tokens too often.

When Apple responds with `410`, or with `400` and `BadDeviceToken` or
`Unregistered`, the relay deletes the row. After any other failure, it drops the
push without retrying and prints Apple's status and reason, but not the device
token. Workers Logs are off, so run `wrangler tail` to read those lines.

A Worker on Cloudflare's free plan can make 50 requests while it handles one
delivery. The relay drops any pushes past that number.

### Notification reasons for a connected client

The relay sends Apple pushes only to phones. Hermes on a Mac posts its own
notifications while it runs, and asks the relay which events should notify its
user. To ask, it adds a `notify` part to its hello:

```json
{ "reasons": ["review_requested", "review", "mention"] }
```

The relay sends `GET /user` to GitHub, as it does for a phone. It stores the
hashes of the user's ID and login, and the reasons, with the socket until the
socket closes. The relay ignores a malformed `notify` part and opens the
session as usual.

When a delivery should notify the client's user, the relay adds a `notify`
field to the event message:

```json
{
  "type": "event",
  "event": "issue_comment",
  "delivery": "<the X-GitHub-Delivery header>",
  "notify": { "repository": 7, "number": 5, "reason": "comment", "comment": 81 },
  "payload": { "…": "GitHub's payload" }
}
```

`notify` has the same fields as the `hermes` part of a push, without `user`.
The relay picks the reason from the table in
[Who gets a notification](#who-gets-a-notification), with these differences:

- The relay doesn't know which teams a client's user is on. For a team's review
  request, the relay adds `notify` to the event for every client that turned
  `team_review_requested` on, and includes the team, as in
  `"team": "acme/reviewers"`. The client checks that its user is on that team.
- The relay forwards an event only to a client whose user can see the
  repository, so a user who loses access to a repository also stops getting
  notifications for it.
- The relay never sends `ready_to_merge`, `new_commits`, or `conflicts` in
  `notify`. The client detects those three itself: after a refresh, it compares
  each pull request's states with the states that it saved after the previous
  refresh.

### Apple's push key

The operator stores the key, its ID, and the developer team's ID in three Worker
secrets. If any of them is missing, the relay runs with notifications off and
ignores the `push` part of a hello.

| Name | Kind | Value |
|---|---|---|
| `APNS_KEY` | Secret | The text of the `.p8` file from Apple's developer site. |
| `APNS_KEY_ID` | Secret | The key's ID. |
| `APNS_TEAM_ID` | Secret | The developer team's ID. |
| `APNS_TOPIC` | Variable in `wrangler.jsonc` | The app's bundle ID. |

Apple accepts pushes to an app only from the developer team that owns its bundle
ID, so another operator's relay can't notify the TestFlight app. That operator
has to build Hermes with their own bundle ID and set `APNS_TOPIC` to it.

## Invite codes

An invite code registers one tenant. The operator makes a code and gives it to
the account's owner:

```bash
curl --fail -X POST -H "Authorization: Bearer $OPERATOR_TOKEN" \
  https://hermes-relay.services.coderinserepeat.com/invites
```

| Status | Meaning |
|---|---|
| `201` | `{"invite": "<code>"}`: a new code of 32 hex characters. |
| `401` | The `Authorization` header is not `Bearer` and the operator token. |

```mermaid
sequenceDiagram
    participant O as Operator
    participant W as Relay Worker
    participant I as Invites object
    participant T as Tenant's object
    participant H as Owner's Hermes
    O->>W: POST /invites, with the operator token
    W->>I: issue
    Note over I: Stores the new code
    W-->>O: the code
    O-->>H: the code, by hand
    H->>W: PUT /tenants/#lt;tenant#gt;, with the code
    W->>T: register
    T->>I: redeem the code
    Note over I: Deletes the code
    Note over T: Stores the registration
```

The codes live in one more Durable Object, `Invites`, named `invites`. It
stores each code from the moment it is issued until a tenant registers with
it, and nothing else: not who a code was for, and not which tenant used it.
Using a code deletes it, so a second registration with the same code answers
`403`, and so does one sent after the tenant's App is uninstalled. A code
never runs out on its own, and the relay has no call that cancels one.

Once a tenant is registered, the relay reads the tenant's invite code only to
check that a repeated registration matches the stored registration. The relay has no call that stops a
registered tenant.

`OPERATOR_TOKEN` is a Worker secret. The deploy workflow sets it from the
`relay` environment's secret `RELAY_OPERATOR_TOKEN` on every deploy. While it
is empty, `POST /invites` answers `401` to everything. To make one:

```bash
openssl rand -hex 32
```

## Deploying

The `Relay deploy` workflow runs on a push to `main` that changes `relay/`, and
by hand. It:

1. Runs the same steps as `make relay-check`. The last one, `pnpm build`,
   writes the bundle to `relay/dist/index.js`.
2. Attests the bundle with
   [`actions/attest-build-provenance`](https://github.com/actions/attest-build-provenance).
   The attestation records the bundle's SHA-256, this repository, the workflow,
   and the commit, and goes into Sigstore's public log.
3. Uploads that file with `wrangler deploy --no-bundle`, which does not rebuild
   it. The same step sets `COMMIT` to the commit and `OPERATOR_TOKEN` from the
   `RELAY_OPERATOR_TOKEN` secret. If the `relay` environment has all three
   `APNS_` secrets, the step sets those too. Otherwise the Worker's own `APNS_`
   secrets stay as they are. After you add the secrets to the environment, run
   the workflow by hand.

Anyone can check that a bundle they built came from this repository's workflow:

```bash
gh attestation verify relay/dist/index.js --repo bojanrajkovic/hermes
```

The attestation covers the bundle, not what Cloudflare runs, and `/version` is
the Worker's own report. The `Relay verify` workflow closes that gap. It runs
every hour, and `Relay deploy` calls it after each deploy. It:

1. Downloads the script Cloudflare is running, with
   `relay/scripts/deployed-script.ts`. Cloudflare's
   `GET /accounts/{id}/workers/scripts/{name}/content/v2` returns the uploaded
   modules byte for byte.
2. Runs `gh attestation verify` on it, which fails unless the `Relay deploy`
   workflow of this repository attested a file with the same hash.
3. Reads the Worker's settings with `relay/scripts/check-settings.ts`, and
   fails when it has a Tail Worker, log push, observability, or a binding the
   relay does not use. Those sit outside the script, so its hash does not
   cover them, and a Tail Worker receives each request's address and headers.
   The check also fails when the Worker has only one or two of the three `APNS_`
   secrets.

A red `Relay verify` run means the relay is running something this
repository's workflow did not build, or has a setting that lets something
else observe its requests. Its runs and logs are public.

The workflows' settings live in two GitHub environments, not in the
repository, so only the job that names an environment can read its values. Both
environments allow only the `main` branch.

| Environment | Used by | Setting | Kind | Value |
|---|---|---|---|---|
| `relay` | The deploy job | `CLOUDFLARE_ACCOUNT_ID` | Variable | The Cloudflare account the relay runs in. |
| | | `CLOUDFLARE_API_TOKEN` | Secret | A token that can deploy the `hermes-relay` Worker. |
| | | `RELAY_OPERATOR_TOKEN` | Secret | What the operator sends to make an invite code. |
| | | `APNS_KEY`, `APNS_KEY_ID`, `APNS_TEAM_ID` | Secrets, optional | [Apple's push key](#apples-push-key). |
| `relay-verify` | The verify job | `CLOUDFLARE_ACCOUNT_ID` | Variable | The same account. |
| | | `CLOUDFLARE_API_TOKEN` | Secret | A token that can read the Worker's script. It needs no more than that. |

The verify job runs every hour, so it has its own environment and can hold a
token that cannot deploy.

### The hostname

`hermes-relay.services.coderinserepeat.com` is in a Route 53 zone, and a Worker
custom domain needs its zone on Cloudflare. So the hostname is a Cloudflare for
SaaS custom hostname on the `bojangl.es` zone, which is on Cloudflare:

```mermaid
graph LR
    C[Client or GitHub] -->|hermes-relay.services.coderinserepeat.com| R53[Route 53 CNAME]
    R53 --> F[saas-fallback.bojangl.es]
    F --> CH[Custom hostname on bojangl.es]
    CH -->|Workers route| W[hermes-relay Worker]
```

The CNAME, the custom hostname, its fallback origin, and the route are in the
`home.coderinserepeat.com` repository's Terraform (`terraform/openshortlink/hermes-relay.tf`
and `terraform/route53`). Cloudflare issues the hostname's certificate through
SSL.com, so the `services` zone's CAA record allows `ssl.com`.

The Worker's `workers.dev` address and preview URLs are off in
`wrangler.jsonc`.

Every workflow pins each action to a commit, so a moved tag can't change what
builds, deploys, or verifies the relay. The workflows pass
[zizmor](https://docs.zizmor.sh) with its `auditor` persona and online checks:

```bash
GH_TOKEN=$(gh auth token) uvx zizmor --persona auditor .github/workflows
```

CI's `zizmor` job runs the same audit on a pull request or a push to `main`
that changes a workflow. zizmor fails the job on any finding and adds each
finding to the pull request as an annotation.

Each job pins a runner image version instead of a `-latest` tag, so a new
`-latest` image can't change what a job runs on. Each job also has a time
limit.

## Running your own relay

Anyone can run this Worker in their own Cloudflare account, and point their
tenants at it from Hermes's setup sheet. Then the relay's operator is the
account's owner, not the hosted relay's.

1. In `relay/wrangler.jsonc`, give the Worker an address. Either set
   `workers_dev` to `true`, which serves it at
   `<name>.<your-subdomain>.workers.dev`, or add a route for a hostname in a
   zone your Cloudflare account holds.
2. Make an operator token with `openssl rand -hex 32`, and write it to a file
   outside the repository, as one line: `OPERATOR_TOKEN=<token>`. Wrangler
   refuses the first deploy of this Worker without it.
3. Deploy:

   ```bash
   cd relay && pnpm install --frozen-lockfile && pnpm exec wrangler deploy --secrets-file <path to the file>
   ```

4. Check it answers:

   ```bash
   curl https://<the relay's address>/version
   ```

5. Make an invite code, as [Invite codes](#invite-codes) shows, with your
   relay's address and token.
6. In Hermes, open "Set Up a Relay…", enter the relay's `https` address as the
   server, and use the invite code.

To send notifications, your relay needs [Apple's push key](#apples-push-key).
Your key works only with your own build of the iOS app.

The deploy and verify workflows in this repository deploy the hosted relay.
A fork that wants them sets the two environments' values described under
[Deploying](#deploying).

## Layout

```
relay/
├── src/                  everything the Worker runs, and nothing else
│   ├── index.ts          the Worker's entry: exports the routes and the Tenant and Invites classes
│   ├── http/
│   │   └── app.ts        the routes: parse the request, call the tenant, map the result
│   ├── tenant.ts         the Tenant Durable Object
│   ├── invites.ts        the Invites Durable Object
│   ├── registration.ts   decides whether a registration is accepted
│   ├── delivery.ts       decides what to do with a webhook delivery
│   ├── session.ts        a socket's states, how long each lasts, and the hello message
│   ├── notify.ts         decides which phones a delivery notifies
│   ├── phones.ts         stores the phones that asked for notifications
│   ├── apns.ts           sends pushes to Apple
│   ├── json.ts           parses JSON text without throwing
│   └── github.ts         the calls to GitHub
├── scripts/
│   ├── deployed-script.ts    downloads the script Cloudflare is running
│   ├── check-settings.ts     checks the deployed Worker's settings
│   └── worker-settings.ts    what those settings must be
├── tests/                Vitest tests, run inside the Workers runtime
│   └── lint/             the lint fixture test and its fixture, run by Node
├── wrangler.jsonc        the Worker's name, bindings, and settings
├── vitest.config.ts
├── oxlint.config.ts      the relay's own lint rules, each with a comment saying why
├── oxlint.presets.ts     the rules of ESLint's and typescript-eslint's presets
├── .oxfmtrc.json         the formatter's settings
├── tsconfig.json         the compiler settings, on top of @tsconfig/strictest
├── package.json
├── pnpm-lock.yaml
└── pnpm-workspace.yaml   pnpm's settings: which package versions it refuses, and which build scripts run
```

The repository's `mise.toml` pins the Node and pnpm versions.
[build-system.md](build-system.md#tool-versions) describes it.

The code runs in two places, so it type-checks as four projects. Each has
only the types of the place it runs, so Worker code that reaches for a Node
API fails to compile.

| Project | Covers | Types |
|---|---|---|
| `tsconfig.json` | `scripts/` and the config files beside it, which Node runs | Node |
| `src/tsconfig.json` | The Worker | The Workers runtime, from `wrangler types` |
| `tests/tsconfig.json` | The tests | The Workers runtime and the Vitest plugin |
| `tests/lint/tsconfig.json` | The lint fixture test, which Node runs | Node |

Node runs the scripts as TypeScript, with no build step. The verify workflow
runs them without installing packages, so they and `worker-settings.ts` import
nothing from `node_modules`.

## Packages

[pnpm](https://pnpm.io) installs the relay's packages. `package.json` names
exact versions, and `pnpm add` writes them that way. `pnpm-workspace.yaml`
makes an install fail when:

- A version is less than a day old. Most malicious releases are pulled within
  that day.
- A version was published with weaker trust evidence, such as provenance, than
  an earlier version of the same package. That is the usual sign of a stolen
  publish token.
- A package has a build script that the file doesn't name. The file turns off
  the two the relay's packages have, because pnpm already installs the binary
  each one checks for.

CI's `Lint, test, and bundle` job and the deploy workflow also run
`pnpm audit signatures`, which fails if a package's registry signature doesn't
verify.

Routing uses [Hono](https://hono.dev). Request bodies are checked with
[Zod](https://zod.dev).

## Lint

Oxlint runs the rules, and tsgolint runs the type-aware ones with TypeScript 7,
reading each file's nearest `tsconfig.json`. The rules are in two files:

- `oxlint.presets.ts` holds the rules of ESLint's recommended preset and
  typescript-eslint's `strictTypeChecked` and `stylisticTypeChecked` presets,
  translated for Oxlint, which has no presets of its own.
- `oxlint.config.ts` holds the house rules, each with a comment saying why.

A few house rules shape how the code reads:

- Types, not interfaces, and named return types instead of inline object
  shapes.
- Conditions are real booleans: `if (stub === undefined)`, never `if (!stub)`.
- Every `if` has braces, with a blank line after each block and before each
  `return`.
- No casts that claim more than the compiler knows. Parse with Zod, or narrow
  with a type guard. `worker-settings.ts` narrows by hand, because the verify
  workflow runs it with no packages installed.
- A function that returns a promise is `async` and awaits what it returns.

One cast remains. `sessionOf` in `tenant.ts` reads the session the relay
attached to a socket, behind a disable comment that says why.

Oxlint runs some rules through JavaScript plugins it marks as alpha.
`tests/lint/lint.test.ts` lints `tests/lint/fixtures/violations.ts`, which
breaks a set of rules on purpose, including every rule that runs as an alpha
plugin, and checks the exact count per rule. An Oxlint update that stops a
rule reporting fails that test. `pnpm lint` skips the fixture. Vitest runs
this test in a `node` project and the rest in a `worker` project, inside the
Workers runtime.

## Settings

Workers Logs are off in `wrangler.jsonc`, so Cloudflare keeps no record of the
requests the relay receives.

## Checking a change

```bash
make relay-check
```

This installs the packages, then runs `pnpm check` and `pnpm build`. Nothing
is deployed. It needs [mise](https://mise.jdx.dev), which runs each step with
the pinned Node and pnpm. CI's `Lint, test, and bundle` job runs the same
steps on a pull request that changes `relay/` or `mise.toml`.

The relay's scripts run from `relay/`:

| Script | What it does |
|---|---|
| `pnpm check` | Generates the Worker's types with `wrangler types`, then runs `typecheck`, `lint`, `format:check`, and `test` together and reports every failure instead of stopping at the first. |
| `pnpm typecheck` | `tsc` on each of the four projects under [Layout](#layout), against the types `pnpm check` generated. |
| `pnpm test` | The tests, in a random order. A failing run prints its seed, and `pnpm test --sequence.seed=<seed>` replays that order. |
| `pnpm lint` | [Oxlint](https://oxc.rs/docs/guide/usage/linter), with type-aware rules. |
| `pnpm format` / `format:check` | [Oxfmt](https://oxc.rs/docs/guide/usage/formatter): rewrite the files, or only report. It formats TypeScript and JSON at a width of 100. |
| `pnpm build` | Bundles the Worker into `dist/index.js` with `wrangler deploy --dry-run`. |
| `pnpm dev` | Runs the Worker locally. |

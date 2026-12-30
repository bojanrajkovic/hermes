# How the relay keeps tenants' data from its operator

The [relay](relay.md) passes GitHub's webhook deliveries to Hermes. Those
deliveries hold pull request titles, comments, and lines of source code. The
relay is built so that whoever runs it does not end up holding them.

This page says what the relay handles, who can see each piece, how anyone can
check what is running, and where the protection stops. "The operator" means
whoever controls the Cloudflare account the relay runs in.

## The promise, and what it does not cover

- **An operator who only looks cannot read a tenant's data.** Nothing from a
  delivery is stored or logged, so there is nothing to look at. The operator can
  work out who asked for notifications, as [Notifications](#notifications)
  explains.
- **Someone who steals the operator's credentials is in the same position.**
- **An operator who sets out to intercept deliveries can.** They control the
  hostname the relay is reached at. What the design does is make interception
  take a deliberate change, and make a change to the Worker's code or
  settings show up in public. [Limits](#limits) lists what is not caught.

## What the relay handles

| Data | Example | Where it exists in the relay |
|---|---|---|
| Delivery payloads | A comment's text, a diff hunk, a pull request's title | In memory, for the time one request takes. Never stored, never logged. |
| A user's GitHub tokens | The access and refresh token from a sign-in | In memory, for the time one request takes. The refresh token goes back to the user's Mac. The access token is discarded. |
| A tenant's App secrets | Webhook secret, client secret | Stored in the tenant's Durable Object. Neither one can read a repository. |
| Routing data | Tenant ID, App ID, client ID, repository IDs per open socket | Stored in the tenant's Durable Object. Repository IDs are deleted when their socket closes. |
| Invite codes | A code the operator made for an account's owner | Stored in the `Invites` Durable Object until a tenant registers with it, with nothing about who it was for. The tenant's Durable Object keeps the code it used. |
| The row for each phone that asked for notifications | Device token; hashes of the user's GitHub ID, login, teams, and ignored repositories; the reasons they picked | Stored in the tenant's Durable Object until 30 days after the phone's last hello. [relay.md](relay.md#what-the-relay-stores-for-each-phone) lists what deletes it sooner. |
| What a connected client asked to be notified about | Hashes of the user's GitHub ID and login, the reasons they picked | Stored with the socket in the tenant's Durable Object, and deleted when the socket closes. |
| The operator's Apple push key | The `.p8` key and the tokens signed with it | The key is a Worker secret. Each tenant's Durable Object stores the last token that it signed. Apple accepts a token for an hour. |

## Who holds what

```mermaid
graph TB
    subgraph GitHub
        App["The tenant's own GitHub App"]
        Key["Its private key<br/>(never read by Hermes or the relay)"]
        Log["Its delivery log<br/>(payloads, kept 3 days)"]
    end
    subgraph Tenant["The tenant's account owners"]
        Owners["Can read the delivery log,<br/>make a key, uninstall the App"]
    end
    subgraph Relay["The relay, run by the operator"]
        Secrets["Webhook secret, client secret,<br/>App ID, client ID, invite code"]
        Sessions["Repository IDs for each open socket"]
        Phones["Device tokens and hashes of<br/>phones that want notifications"]
    end
    Apple["Apple's push service"]
    subgraph Phone["A member's phone"]
        PhoneToken["The user's GitHub token,<br/>in the Keychain"]
    end
    subgraph Mac["A member's Mac"]
        Token["Refresh token, in the Keychain"]
        GH["The user's own gh token"]
    end
    Owners --- App
    App --- Key
    App --- Log
    App -->|deliveries| Relay
    Relay -->|events for repositories<br/>the member can see| Mac
    Mac -->|everything Hermes loads| GitHub
    Relay -->|IDs and a fixed title| Apple
    Apple --> Phone
    Phone -->|loads the text| GitHub
```

Three choices put each piece where it is.

**Each tenant owns its GitHub App.** GitHub shows an App's owner every
delivery it sent, payload included, for three days. An App owned by the
relay's operator would hand the operator every tenant's payloads on a GitHub
page, whatever the relay did. So the account's owner creates the App, from
Hermes, and the operator is not an owner or manager of it. The same goes for
the App's private key, which can mint tokens that read the tenant's
repositories: Hermes never reads it, and only the tenant's owners can make
another.

**The relay does not act for the tenant on GitHub.** It holds no private key
and makes no call as the App. Hermes loads everything with the user's own
`gh` token, as it does without a relay.

**GitHub decides who sees what.** A member signs in through the tenant's App.
The relay uses the resulting token once, to ask GitHub which repositories that
member can see, and keeps only their IDs. When there are none, it asks GitHub
whether the user belongs to the organization Hermes names, and closes the
socket of someone who doesn't. When a phone or a connected client asks for notifications, the
relay also asks GitHub who the user is, and stores hashes of the ID and the login. It
never stores a readable login, an organization, or a GitHub token.

## The life of a delivery

```mermaid
sequenceDiagram
    participant G as GitHub
    participant W as Relay Worker
    participant T as Tenant's Durable Object
    participant M as A member's Mac
    participant A as Apple
    G->>W: POST /hook/#lt;tenant#gt;, signed, with the payload
    W->>T: event name, signature, body
    Note over T: Check the signature against the stored webhook secret.
    Note over T: Read `action` and `repository.id`.
    Note over T: Look up which open sockets can see that repository.
    T-->>M: the body, byte for byte, over the socket
    opt a phone in the tenant asked for notifications
        Note over T: Read who is involved and who is mentioned.<br/>Compare their hashes with the stored ones.
        T->>A: IDs and a fixed title
    end
    T-->>W: accepted
    W-->>G: 202
    Note over W,T: The request ends. The payload is gone from the relay.
```

- **No part of the payload is written.** There is no queue, no cache, and no
  retry buffer. If a delivery arrives while a member's socket is closed, the
  relay doesn't send it when the member reconnects. Hermes's own refresh picks up
  the change. A delivery can change a phone's row. The relay records when it last
  sent a silent push and whether another is due, or deletes the row.
- **The relay reads only the fields that decide who to send it to.** To forward a
  delivery, it reads `action` and `repository.id`. When a phone or a connected client in
  the tenant asked for notifications, the relay also reads:
  - the IDs of the pull request's author, the requested reviewer, the sender,
    and a removed member
  - the organization's login, the repository's name, and the requested team's
    slug
  - the numbers of the pull request, the issue, the comment, and the review
  - a check suite's conclusion and pull request numbers
  - the text of a new comment, a submitted review, or a new pull request's
    description, to find each `@login` in it

  These fields stay in memory only until the request ends. The relay never stores
  or logs them. `Payload` in `relay/src/notify.ts` lists every one.
- **Nothing from a delivery is logged.** Workers Logs are off, and the relay's
  error handler prints nothing. When Apple refuses a push, the relay prints
  Apple's status and reason. The request records Cloudflare can give a Worker's
  operator hold addresses and headers, not request bodies.

## Notifications

[relay.md](relay.md#notifications) describes how notifications work, and why
[only the operator with the app's own push key](relay.md#apples-push-key) can
send them. This section says what each party can learn from them.

- **Apple** receives:
  - the device token
  - a hash of the user's GitHub ID
  - the repository's ID, and the number of the pull request or issue
  - the reason
  - the ID of the comment or review

  The phone loads the title, the names, and the text from GitHub, so Apple never
  receives them.
- **The operator** can read the rows. The hashes don't hide who the users are.
  GitHub user IDs are numbers and logins are public, so anyone can hash all of
  them and look for a match. Mixing a secret key into the hashes wouldn't help,
  because the operator can read any key the relay can use. So the operator can
  work out which GitHub users asked for notifications, in which tenant, and for
  what. The expiry day also shows when each phone last connected. Each row
  stores a hash for every repository that the user ignores. The operator can't
  reverse those hashes into names, but can hash a name that they know or guess
  and check whether a user ignores that repository.
- **The operator, or someone who steals the operator's Apple key and the device
  tokens,** can send those phones fake notifications with any text. They can't
  use the key or the tokens to read data from GitHub or from the phone.
- **A member of the tenant** can claim any team. The phone sends its team hashes
  and the relay can't check them, so a member can receive a notification for
  another team's review requests. That notification contains only IDs, the
  reason, and a fixed title. The phone can load the pull request only if its
  user can see it on GitHub.
- **Every phone in the tenant** that has `ready_to_merge`, `new_commits`, or
  `conflicts` turned on gets a silent push when any pull request in the tenant
  changes, at most once every 20 minutes. The push tells the phone only that
  something changed, possibly in a repository that its user can't see.

The relay notifies a user without checking whether they can see the repository,
because it stores a user's repository list only while that user's socket is
open. If a comment mentions someone who can't see the repository, their
phone receives only IDs, the reason, and the fixed title.

## Tokens

```mermaid
sequenceDiagram
    participant M as A member's Mac
    participant R as Relay
    participant G as GitHub
    M->>R: open a socket (no token in the request)
    M->>R: first message: the refresh token
    R->>G: use the refresh token (with the App's client secret)
    G-->>R: access token, new refresh token
    R->>G: which repositories can this user see?
    G-->>R: the list
    Note over R: Keep the repository IDs. Drop the access token.
    R-->>M: the new refresh token, as the socket's first message
    Note over M: Store it in the Keychain.
```

The token GitHub issues can read only what both the tenant's App and the user
can read. The relay holds it for one request. GitHub replaces the refresh token
on every use, so the one in the Keychain is the only one that works.

**Tokens never travel where the operator can look.** Cloudflare can show a
Worker's operator each request's address and headers. It never shows a request
body or what a socket carries. So the refresh token goes in a socket's first
message, and the sign-in uses PKCE: GitHub's one-time code does pass through
the relay's address, but GitHub issues nothing for it without a verifier that
Hermes sends only in a request body.

## What the operator can see

| By | The operator learns | Left in public view |
|---|---|---|
| Doing nothing | Request counts and timing for the Worker. | — |
| Calling `POST /invites` with the operator token | Nothing. The call makes an invite code and returns it. It reads no tenant's storage. | — |
| Reading the Durable Objects' storage in Cloudflare's dashboard | Which accounts are tenants (from the App's client ID); each tenant's App ID, client ID, two secrets, and invite code; the repository IDs of open sockets; for each open socket whose client asked for reasons, the hashes of the user's ID and login; and, for each phone that asked for notifications, [its row](#notifications), which identifies the GitHub user. No payloads and no GitHub tokens: they are not there. | No. Each query is written to Cloudflare's audit log, which only the operator reads. |
| Deploying different code | Anything, including payloads. | Yes. The hourly check fails, because the running script is no longer one this repository's workflow attested. |
| Changing the Worker's settings, such as attaching a Tail Worker | Request addresses and headers: which tenants are active and when. No payloads and no tokens, because neither is ever in an address or a header. | Yes. The hourly check reads the Worker's settings and fails. |
| Pointing the hostname at another Worker | Anything, including payloads. | No. See [Limits](#limits). |

The operator can always learn who the tenants are, and which GitHub users asked
for notifications. The promise is about their data, not their identity.

## Checking what runs

The relay's code is public, but that only helps if the code that runs is the
code that is published.

```mermaid
graph LR
    Src["Source in this repository"] --> Build["Relay deploy workflow<br/>builds the bundle"]
    Build --> Att["Attestation of the bundle's hash<br/>in Sigstore's public log"]
    Build --> Dep["Uploads that same file<br/>to Cloudflare"]
    Dep --> Run["The running Worker"]
    Run --> Ver["Relay verify workflow, hourly:<br/>downloads the running script"]
    Att --> Ver
    Ver --> Res["Public run: pass or fail"]
```

- The deploy workflow builds the bundle, attests its hash, and uploads that
  exact file. The attestation names this repository, the workflow, and the
  commit.
- Every hour, the verify workflow downloads the script Cloudflare is running
  and checks that the deploy workflow attested a file with the same hash.
- The same run reads the Worker's settings, and fails when it has a Tail
  Worker, log push, observability, or a binding the relay does not use.
- Both workflows' runs and logs are public. A failed verify run means the
  Worker is running something this repository did not build.
- `GET /version` reports the commit the Worker was built from, and Hermes
  shows it beside each tenant. It is the Worker's own word, so it tells an
  honest relay's version and proves nothing about a dishonest one.

[relay.md](relay.md#deploying) has the workflows' details.

## Limits

These are the ways the protection stops. They are stated here so a tenant can
decide with them in view.

- **Cloudflare sees everything.** It ends the TLS connection and runs the
  code. A tenant trusts Cloudflare as it would any host.
- **The hourly check covers the Worker, not the hostname.** The operator
  controls DNS and routing. A second Worker placed in front of the relay
  could read every delivery and pass it on, and the check would still pass.
  Cloudflare records such a change in the account's audit log, which only the
  operator reads.
- **The check runs hourly.** A setting changed and changed back between two
  runs is not caught.
- **Reading stored secrets leaves no public trace.** Someone with the
  webhook secret can send forged deliveries to that tenant's members and trigger
  notifications on their phones. They can't use the secret to read data.
- **A dropped connection can cost a sign-in.** If the connection drops after
  GitHub replaces the refresh token and before the Mac receives the new one,
  the member signs in again. A repository listing that fails after the
  refresh also makes the member sign in again.

None of these is closed by cryptography. Closing them fully would take
hardware attestation, where the host signs a statement of what it is running.
Cloudflare Workers does not offer that.

## What a tenant can do

- **Run the relay themselves.** The Worker deploys to any Cloudflare account,
  and Hermes takes any relay's address at setup. Then the tenant is the
  operator. See [relay.md](relay.md#running-your-own-relay).
- **Leave at any time.** Uninstalling the App stops deliveries at GitHub. The
  relay deletes everything it stored for the tenant when GitHub reports the
  uninstall.
- **See what the App can read.** The App's permissions are on its GitHub
  page: read access to pull requests, issues, checks, commit statuses, and
  the organization's members. It has no Contents permission. Read access to
  pull requests does include their diffs.

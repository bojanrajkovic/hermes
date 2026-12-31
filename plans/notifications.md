# Notifications

Hermes shows notifications on iPhone, iPad, and the Mac. Every
notification needs a [relay](relay.md):

- **On iPhone and iPad**, the relay sends notifications through Apple's push
  service, so they arrive while the app is closed.
- **On the Mac**, Hermes posts notifications itself, and only while it runs. The
  relay sends a reason with each event that should notify the user. See
  [On the Mac](#on-the-mac).

The iOS app and the Mac app have the same reasons, text, and switches. A user who
has both apps gets a notification on each device.

On iPhone and iPad, a notification takes one of two paths:

- **An alert** is about one event, such as a review or a comment. The relay sends
  it as soon as GitHub reports the event. iOS plays the default sound when the
  alert arrives.
- **A silent push** says that some pull request may have changed state. The app
  wakes in the background, reloads the lists, and finds the change itself. iOS
  decides when to deliver a silent push, so these notifications can be late.
  The app posts them without a sound.

| Reason | Code | Path | On by default |
|---|---|---|---|
| Review requested | `review_requested` | Alert | Yes |
| Team review requested | `team_review_requested` | Alert | No |
| Reviews of your pull request | `review` | Alert | Yes |
| Comments on your pull request | `comment` | Alert | Yes |
| Mentions | `mention` | Alert | Yes |
| Checks failed | `checks_failed` | Alert | Yes |
| New commits after your review | `new_commits` | Silent push | Yes |
| Ready to merge | `ready_to_merge` | Silent push | Yes |
| Conflicts or needs rebase | `conflicts` | Silent push | Yes |

`PushReason` in `GitHubKit` lists the reasons.

## Where the code is

| Part | Where |
|---|---|
| The payload, the relay's messages, the hashes, the text, and the shared token lock | `GitHubKit` |
| `NotificationChoices`, which saves the user's choices and each owner's states, and the comparison of states | `StateKit` |
| `Relays`, which reconnects when the hello's `push` or `notify` part changes | `StateKit` |
| The switches for the reasons | `HermesUI` |
| `PushModel`, the Notifications sheet, and the question about notifications | `MobileShell` |
| `Notifier`, the Notifications pane, the setup page, and the question about notifications | `Hermes` |
| The app delegate, which passes iOS's calls to `PushModel` | `Mobile/App` |
| The notification extension's entry point | `Mobile/NotificationExtension` |

## Turning notifications on

The sections from here to [On the Mac](#on-the-mac) describe the iPhone and iPad
app.

After the app first connects to a relay that sends notifications, it asks "Get
notifications through this relay?" It asks once per device. The app shows iOS's
own permission question only after the user taps Get Notifications, because iOS
asks only once. The app shows its question in the same alert as [the question
about joining a relay](relay-client.md#on-iphone-and-ipad), so the two never
overlap.

Notifications… in the account menu opens `NotificationsView`, a sheet with a
switch for all notifications and one for each reason. The choices apply to every
relay and every signed-in user. In two cases, the sheet has no switches:

- If the user turned notifications off in iOS's settings, it shows an Open
  Settings button.
- If none of the device's relays sends notifications, it says so.

## Registering with a relay

The app registers the device in [the hello](relay-client.md#the-connection), the
first message on a connection:

```json
{
  "type": "hello",
  "refreshToken": "<refresh token>",
  "push": {
    "token": "<device token in hex>",
    "environment": "production",
    "teams": ["<hash>"],
    "reasons": ["comment", "review"],
    "ignored": ["<hash>"]
  }
}
```

- `environment` is `sandbox` in a debug build, because Apple issues a debug
  build's token for its test servers.
- `teams` has the hash of each of the current user's teams. The relay uses them
  only for team review requests, so the app sends them only while Team review
  requested is on.
- An empty `reasons` list makes the relay delete what it stores about the device.
- `ignored` has the hash of each repository on the ignore list, such as the hash
  of `repository:acme/api`. The relay skips alerts about those repositories,
  because iOS shows every alert that arrives.

The relay reads only the hello, so the app reconnects to change the registration.
`Relays.updateNotifications()` compares the `push` part that each connection sent with the
one that the app would send now, and reconnects each tenant where they differ. It
runs when:

- the Notifications sheet closes
- Apple sends a new device token
- the app comes to the front, because the user can change iOS's setting
- the user's teams change
- the ignore list changes, on this device or through iCloud

Besides the switch, four events turn notifications off:

- **The user removes a relay.** The app opens one more connection to that relay
  and sends an empty `reasons` list. If the app goes to the background first, it
  asks iOS for time to finish.
- **A user signs out.** The app opens one more connection to each relay that
  [it forgets](relay-client.md#on-iphone-and-ipad), and sends an empty list.
  After the last user signs out, it opens these connections before it closes the
  others.
- **GitHub ends the last sign-in.** The relays stay on the device, so the app
  reconnects to each one with an empty list before it closes the connections.
- **The user turns notifications off in iOS's settings.** The app sends an empty
  list the next time it comes to the front.

`push` in the relay's session message says whether the relay can send
notifications. `Relays.sendsNotifications` contains the IDs of the tenants whose
relay can send them.

## An alert

The alert contains only IDs and a placeholder text. It passes through Apple's
servers, so the relay leaves out names and titles. The notification extension,
`HermesNotify`, replaces the text before iOS shows the notification:

```mermaid
sequenceDiagram
    participant G as GitHub
    participant R as Relay
    participant P as Apple
    participant E as HermesNotify
    participant K as Keychain
    participant A as Hermes
    G->>R: webhook: a new comment
    R->>P: alert: IDs, placeholder text
    P->>E: alert
    E->>K: finds the sign-in whose user ID has the push's hash
    E->>G: loads the pull request and the comment
    G-->>E: title, author, text
    E->>E: writes the notification
    Note over E: shows the placeholder text if anything fails
    E-->>A: the user taps: opens the comment's page
```

`NotificationText.load` finds the user, loads the pull request or issue by the
repository's ID and the number, and loads the comment or review by its ID. The
title is the pull request's title, and the subtitle is `owner/repo #number`. The
body is one sentence, such as "monalisa approved." or the start of a comment. An
excerpt leaves out code blocks, quotes, and Markdown's punctuation.

`PushDelivery` delivers the notification once. It delivers the placeholder text
in three cases:

- No sign-in matches the push's hash.
- A request to GitHub fails.
- The extension runs out of time.

## A silent push

No single event reports that a pull request is ready to merge, has new commits
after the user's review, or has conflicts. The app finds these states itself:

```mermaid
sequenceDiagram
    participant R as Relay
    participant P as Apple
    participant A as Hermes, in the background
    participant G as GitHub
    R->>P: silent push: the user's hash
    P->>A: wakes the app
    A->>A: restores the lists from the cache
    A->>G: refreshes the lists
    G-->>A: what changed
    A->>A: StateChanges compares the states with the saved ones
    A->>A: posts a notification for each new state whose switch is on
    A->>A: saves the states and the lists
```

`PushModel.refresh(for:)` refreshes each owner whose lists are in the cache, and
the selected owner. `StateChanges` in `StateKit` then compares the states of each
owner's pull requests with the saved ones:

- **The app saves only the states that are true now.** If a pull request stops
  being ready to merge and becomes ready again, the app posts another
  notification.
- **The first comparison for an owner only saves the states.** Otherwise, the app
  would post a notification for every state that is already true.
- **A pull request keeps its saved states while GitHub computes whether it can
  merge.** After a push to the base branch, GitHub reports the merge state as
  unknown for a while. Without this exception, the app would post "Ready to
  merge" again after every such push.
- **The app compares an owner's states only after a successful refresh.** After a
  failed one, the saved states stay the same.

The states come from `attentionReasons`, which
[the Inbox](attention-inbox.md) also uses. The app skips ignored repositories.
While the app is on screen, it only saves the states after each refresh, because
the user can see the Inbox.

The app caches only the current user's lists, so it refreshes only those. It
ignores a silent push for another signed-in user.

After a silent push, iOS lets the app run for about 30 seconds. The app logs how
long each refresh took:

```sh
log stream --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "push"'
```

## Taps and banners

Each notification stores the address of its page on github.com, with the anchor
of the comment or review. A tap opens the page through `LinkRoute`, as
[a link](ios.md#links) does. If the notification is for another signed-in user,
the app switches to that user first.

While the app is on screen, a notification shows as a banner, unless its pull
request is the one that is open. Notifications about the same pull request share
a thread, so iOS groups them.

## On the Mac

`Notifier` posts the Mac's notifications as local notifications, which work
without Apple push registration, an extension, or an entitlement.

### The Mac's screens

The Notifications pane in Settings has Allow Notifications and the same switches
as the iOS sheet. Each Mac saves its own choices, which apply to every relay.
First-run setup has a page with Allow Notifications too.

After the user finishes first-run setup and Hermes connects to a relay that can
send reasons, Hermes asks "Get notifications through this relay?" It asks once
per Mac. macOS asks for permission only after the user picks Get
Notifications or turns on Allow Notifications. If the user turns notifications
off in System Settings, the pane has a button that opens System Settings.

If none of the user's relays can send reasons, the pane shows a message
instead of the switches.

### Asking a relay for reasons

While notifications are on, the hello has a `notify` part with the alert reasons
whose switches are on:

```json
{
  "type": "hello",
  "refreshToken": "<refresh token>",
  "notify": { "reasons": ["comment", "review"] }
}
```

When a switch changes, `Relays.updateNotifications()` reconnects each tenant
whose relay can send reasons. Such a relay sets `notify` to true in its session
message. `Relays.namesReasons` contains the IDs of those tenants.

### An event with a reason

The relay adds a `notify` object to an event that should notify the user. The
object has the same IDs as an alert, so `NotificationText.load` writes the same
text on both platforms:

```mermaid
sequenceDiagram
    participant G as GitHub
    participant R as Relay
    participant H as Hermes on the Mac
    G->>R: webhook: a new comment
    R->>H: event: payload, and notify with the reason and IDs
    H->>H: applies the event to the store
    H->>H: checks the reason's switch, the team, and the ignore list
    H->>G: loads the pull request and the comment
    G-->>H: title, author, text
    H->>H: posts the notification, with the default sound
```

- **Team review requests.** The relay doesn't know the user's teams, so it includes
  the team in `notify`. Hermes posts the notification only if the user is on
  that team.
- **Ignored repositories.** Hermes skips the notification if the event's
  repository is on [the ignore list](store.md#the-ignore-list). The Mac checks the list itself, so
  its hello doesn't include the list. The Mac compares repository names without
  regard to case, as the relay does with a phone's list.
- **A failed request.** If Hermes can't load the text from GitHub, it logs the
  error and posts nothing.

### New states on the Mac

Hermes also notifies the user when a pull request gets new commits after a review,
becomes ready to merge, or gets conflicts. It finds these states as
[the iOS app does](#a-silent-push): after each refresh that succeeds, `Notifier`
compares the owner's states with the saved ones. While Hermes is the active app,
`Notifier` saves the states without posting. These notifications are silent. Like
the others, they need a relay that can send reasons.

### Clicks and banners on the Mac

A click opens the notification's page in a Hermes window, as a `hermes://` link
does. While Hermes is the active app, a notification shows as a banner, unless
the front window shows its pull request.

## Testing

To test a notification on the Mac without a relay, use
[`HERMES_RELAY_FRAME`](build-system.md).

The simulator can't run the extension or wake the app. There, `xcrun simctl push`
shows an alert with its placeholder text and rejects a silent push. To test
either path fully, use a device and a relay with a push key.

The [demo](ios.md#building-for-ios) has screens for the Notifications sheet and
for the question about notifications.

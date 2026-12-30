# Notifications on iPhone and iPad

A [relay](relay.md) can send notifications to the iPhone and iPad app through
Apple's push service. This page describes the app's side: what the user can
choose, how a notification gets its text, and how the app finds a change that no
single event reports. The Mac app has no notifications.

A notification takes one of two paths:

- **An alert** is about one event, such as a review or a comment. The relay sends
  it as soon as GitHub reports the event.
- **A silent push** says that some pull request may have changed state. The app
  wakes in the background, reloads the lists, and finds the change itself. iOS
  decides when to deliver a silent push, so these notifications can be late.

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
| The payload, the hashes, the text, and the shared token lock | `GitHubKit` |
| The hello's `push` part, and the comparison of states | `StateKit` |
| `PushModel`, the Notifications sheet, and the question | `MobileShell` |
| The app delegate, which passes iOS's calls to `PushModel` | `Mobile/App` |
| The notification extension's entry point | `Mobile/NotificationExtension` |

## Turning notifications on

After the app first connects to a relay that sends notifications, it asks "Get
notifications through this relay?" It asks once per device. Only a tap on Get
Notifications leads to iOS's own question, because iOS asks only once. The app
shows its question in the same alert as [the question about joining a
relay](relay-client.md#on-iphone-and-ipad), so the two never overlap.

Notifications… in the account menu opens `NotificationsView`, a sheet with a
switch for all notifications and one for each reason. The choice applies to every
relay and every signed-in user. In two cases, the sheet has no switches:

- If the user turned notifications off in iOS's settings, it shows an Open
  Settings button.
- If none of the device's relays sends notifications, it shows a message.

## Registering with a relay

The relay learns about a device from [the hello](relay-client.md#the-connection):

```json
{
  "type": "hello",
  "refreshToken": "<refresh token>",
  "push": {
    "token": "<device token in hex>",
    "environment": "production",
    "teams": ["<hash>"],
    "reasons": ["comment", "review"]
  }
}
```

- `environment` is `sandbox` in a debug build, because Apple issues a debug
  build's token for its test servers.
- `teams` has the hash of each of the current user's teams. The app sends them
  only while Team review requested is on, because the relay needs them only for
  that.
- An empty `reasons` list makes the relay delete what it stores about the device.

The relay reads only the hello, so the app reconnects to change the registration.
`Relays.updatePush()` compares what each connection sent with what the app wants
now, and reconnects the tenants where the two differ. It runs when:

- the Notifications sheet closes
- Apple sends a new device token
- the app comes to the front, because the user can change iOS's setting
- the user's teams change

Notifications stop in three ways besides the switch. When the last user signs
out, the app reconnects with an empty list before it closes the connections. When
the user removes a relay, the app opens one more connection to it with an empty
list. When the user turns notifications off in iOS's settings, the app sends an
empty list the next time it comes to the front.

`push` in the relay's session message says whether the relay can send
notifications. `Relays.sendsNotifications` saves the answer for each tenant.

## An alert

The alert contains IDs and a placeholder text, and no names or titles, because it
passes through Apple's servers. The notification extension, `HermesNotify`,
replaces the text before iOS shows the notification:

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

`PushDelivery` delivers the notification once. It delivers the relay's own text
when no sign-in matches, when GitHub refuses a request, or when iOS says that the
extension's time is up.

## A silent push

Three reasons are states of a pull request, not events: ready to merge, new
commits after the user's review, and conflicts. The app finds them itself:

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

- **Only what is true now is saved.** A pull request that stops being ready to
  merge and becomes ready again notifies again.
- **The first comparison for an owner only saves.** Otherwise, every state would
  be new.
- **A pull request keeps its saved states while GitHub computes whether it can
  merge.** After a push to the base branch, GitHub reports the answer as unknown
  for a while. Without this exception, each such push would repeat every "Ready to
  merge".
- **A failed refresh changes nothing.** The app compares an owner's states only
  after a refresh that finished.

`attentionReasons` supplies the states, so a notification agrees with
[the Inbox](attention-inbox.md). Ignored repositories don't notify. While the app
is on screen, it saves the states after each refresh and posts nothing, because
the user can see the Inbox.

The app refreshes only the current user's lists, because it caches no other
user's. A silent push for another signed-in user does nothing.

iOS gives the app about 30 seconds for each wake. The log has the time that a
wake took:

```sh
log stream --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "push"'
```

## Taps and banners

Each notification stores the address of its page on github.com, with the anchor
of the comment or review. A tap opens the page through `LinkRoute`, as
[a link](ios.md#links) does. If the notification is for another signed-in user, the app
switches to that user first.

While the app is on screen, a notification shows as a banner, unless its pull
request is the one that is open. Notifications about the same pull request share
a thread, so iOS groups them.

## Testing

The simulator can't run the extension or wake the app. `xcrun simctl push` shows
an alert with the placeholder text, without running the extension, and refuses a
silent push. Both paths need a device and a relay with a push key.

The [demo](ios.md#building-for-ios) has a screen for the sheet and one for the
question.

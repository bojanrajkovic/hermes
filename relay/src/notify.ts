import type { Nodes } from "mdast";
import { fromMarkdown } from "mdast-util-from-markdown";
import { z } from "zod";

/** The events that the relay sends a visible notification for as soon as they happen. */
const AlertReason = z.enum([
  "review_requested",
  "team_review_requested",
  "review",
  "comment",
  "mention",
  "checks_failed",
]);
export type AlertReason = z.infer<typeof AlertReason>;

/** The pull request states that the phone works out itself after a silent push wakes it. */
const StateReason = z.enum(["ready_to_merge", "new_commits", "conflicts"]);

/** Everything a phone can ask to be notified about. */
export const PushReason = z.enum([...AlertReason.options, ...StateReason.options]);
export type PushReason = z.infer<typeof PushReason>;

/** Returns the reasons in `names` that this relay recognizes, and ignores every other name. */
export function pushReasons(names: string[]): PushReason[] {
  return PushReason.options.filter((reason) => names.includes(reason));
}

/** A phone that asked for notifications. This is all the relay stores about it. */
export type Phone = {
  /** Apple's token for the app on this phone, in hex. */
  token: string;
  /** Which of Apple's servers issued the token. */
  environment: "production" | "sandbox";
  /** `nameHash("user", <GitHub user ID>)` */
  user: string;
  /** `nameHash("login", <GitHub login>)` */
  login: string;
  /** `nameHash("team", <organization>/<team slug>)` for each team. The phone computes these. */
  teams: string[];
  /**
   * `nameHash("repository", <owner>/<name>)` for each repository that the user ignores. The phone
   * computes these.
   */
  ignored: string[];
  reasons: PushReason[];
  /** The last day the relay keeps this phone, in days since 1970. */
  expiresOn: number;
  /** When the relay last sent this phone a silent push, in Unix seconds, or 0 if it hasn't. */
  silentPushAt: number;
  /** Whether the relay held back a silent push since then and has to send one when the wait ends. */
  silentPushOwed: boolean;
};

/** One notification for one phone. */
export type Alert = {
  phone: Phone;
  repository: number;
  /** The pull request's number, or the issue's. */
  number: number;
  reason: AlertReason;
  detail: Detail;
};

/**
 * The ID of the comment or review that a notification is about. Empty for other notifications.
 * `comment` is the ID of a comment in the conversation, and `reviewComment` is the ID of a comment
 * on the diff. The phone loads each kind from a different GitHub address.
 */
type Detail =
  | { comment: number }
  | { reviewComment: number }
  | { review: number }
  | Record<string, never>;

/** A connected client that asked the relay to add the notification reason to its events. */
export type Listener = Pick<Phone, "user" | "login" | "reasons">;

/**
 * One notification for one connected client. The relay sends it as the `notify` field of that
 * client's event message.
 */
export type Notice = Omit<Alert, "phone"> & {
  /**
   * The requested team, as `acme/reviewers`, when the reason is a team review request. The relay
   * doesn't know which teams a client's user is on, so the client checks that its user is on
   * this team.
   */
  team?: string;
};

export type PushPlan =
  /** Someone lost access: delete the phones of the user with this hash. */
  | { action: "forget"; user: string }
  /**
   * Send these notifications. `notices[i]` is the notice for `listeners[i]`, or `undefined` when
   * the delivery doesn't notify that listener. `silent` says whether a pull request's state may
   * have changed.
   */
  | { action: "send"; alerts: Alert[]; notices: (Notice | undefined)[]; silent: boolean };

const Person = z.object({ id: z.number() }).nullish();
const Text = z.object({ id: z.number(), body: z.string().nullish() }).nullish();

// The fields of a GitHub payload that decide who gets a notification.
const Payload = z.object({
  action: z.string().nullish(),
  repository: z.object({ id: z.number(), full_name: z.string() }).nullish(),
  organization: z.object({ login: z.string() }).nullish(),
  sender: Person,
  member: Person,
  membership: z.object({ user: Person }).nullish(),
  requested_reviewer: Person,
  requested_team: z.object({ slug: z.string() }).nullish(),
  pull_request: z
    .object({ number: z.number(), user: Person, body: z.string().nullish() })
    .nullish(),
  issue: z
    .object({ number: z.number(), user: Person, pull_request: z.object({}).optional() })
    .nullish(),
  comment: Text,
  review: Text,
  check_suite: z
    .object({
      conclusion: z.string().nullish(),
      pull_requests: z.array(z.object({ number: z.number() })).nullish(),
    })
    .nullish(),
});

type Payload = z.infer<typeof Payload>;

type NameKind = "user" | "login" | "team";

/** The people to notify for one reason. `names` contains the strings to pass to `nameHash`. */
type Audience = { reason: AlertReason; kind: NameKind; names: string[] };

/**
 * Returns the SHA-256, in hex, of a user ID, a login, a team, or a repository. The hashed text
 * starts with the kind, as in `team:acme/reviewers`.
 */
export async function nameHash(kind: NameKind | "repository", name: string): Promise<string> {
  const text = new TextEncoder().encode(`${kind}:${name.toLowerCase()}`);

  return new Uint8Array(await crypto.subtle.digest("SHA-256", text)).toHex();
}

/**
 * Decides which phones and which connected clients a verified delivery notifies. `payload` is
 * GitHub's body, parsed.
 */
export async function pushPlan(
  event: string,
  payload: unknown,
  phones: Phone[],
  listeners: Listener[] = [],
): Promise<PushPlan> {
  const nobody = listeners.map(() => undefined);
  const parsed = Payload.safeParse(payload);
  if (!parsed.success) {
    return { action: "send", alerts: [], notices: nobody, silent: false };
  }

  const removed = removedUser(event, parsed.data);
  if (removed !== undefined) {
    return { action: "forget", user: await nameHash("user", String(removed)) };
  }

  const occasion = await occasionOf(event, parsed.data);

  return {
    action: "send",
    alerts: occasion === undefined ? [] : alertsFor(occasion, phones),
    notices: occasion === undefined ? nobody : listeners.map((one) => noticeFor(occasion, one)),
    silent: changesState(event, parsed.data),
  };
}

/** The user a delivery says was removed from the organization or from a repository. */
function removedUser(event: string, payload: Payload): number | undefined {
  switch (`${event}.${payload.action ?? ""}`) {
    case "organization.member_removed":
      return payload.membership?.user?.id;
    case "member.removed":
      return payload.member?.id;
    default:
      return undefined;
  }
}

/** Whether a delivery can make a pull request ready to merge, cause conflicts, or add commits. */
function changesState(event: string, payload: Payload): boolean {
  return (
    ["pull_request", "pull_request_review", "status"].includes(event) ||
    (event === "check_suite" && payload.action === "completed")
  );
}

/** The pull request or issue that a delivery is about, and the audiences that it could notify. */
type Occasion = Pick<Alert, "repository" | "number" | "detail"> & {
  /**
   * The hash of the user who caused the delivery, or `undefined` when that user can still be
   * notified.
   */
  actor: string | undefined;
  /** `nameHash("repository", <owner>/<name>)` for the delivery's repository. */
  repositoryHash: string;
  audiences: (Audience & { hashes: Set<string> })[];
};

async function occasionOf(event: string, payload: Payload): Promise<Occasion | undefined> {
  const { pull_request: pull, issue, check_suite: suite, sender } = payload;
  const repository = payload.repository?.id;
  const name = payload.repository?.full_name;
  // For a fork's commit, GitHub sends a check suite with an empty `pull_requests` list.
  const number = pull?.number ?? issue?.number ?? suite?.pull_requests?.[0]?.number;
  if (repository === undefined || name === undefined || number === undefined) {
    return undefined;
  }

  // The relay skips the person who caused the delivery. Check suites are the exception,
  // because the sender pushed the commit and needs to know that its checks failed.
  const actor =
    event === "check_suite" || sender === undefined || sender === null
      ? undefined
      : await nameHash("user", String(sender.id));
  const audiences = await Promise.all(
    audiencesOf(event, payload).map(async (audience) => ({
      ...audience,
      hashes: new Set(
        await Promise.all(audience.names.map(async (name) => await nameHash(audience.kind, name))),
      ),
    })),
  );

  return {
    repository,
    number,
    detail: detailOf(event, payload),
    actor,
    repositoryHash: await nameHash("repository", name),
    audiences,
  };
}

function alertsFor(
  { actor, repositoryHash, audiences, ...about }: Occasion,
  phones: Phone[],
): Alert[] {
  return phones
    .filter((phone) => phone.user !== actor && !phone.ignored.includes(repositoryHash))
    .flatMap((phone) => {
      const audience = audienceOf(phone, phone.teams, audiences);

      return audience === undefined ? [] : [{ phone, ...about, reason: audience.reason }];
    });
}

function noticeFor(
  { actor, audiences, repository, number, detail }: Occasion,
  listener: Listener,
): Notice | undefined {
  const audience = listener.user === actor ? undefined : audienceOf(listener, "unknown", audiences);
  if (audience === undefined) {
    return undefined;
  }

  const [team] = audience.kind === "team" ? audience.names : [];

  return {
    repository,
    number,
    detail,
    reason: audience.reason,
    ...(team === undefined ? {} : { team }),
  };
}

/**
 * Returns the first audience that includes this phone or client and whose reason the phone or
 * client turned on.
 *
 * The relay compares each kind of hash separately because it can't check team hashes, and a
 * phone could send another person's user hash as a team hash. When `teams` is `"unknown"`, every
 * team review request matches.
 */
function audienceOf(
  { user, login, reasons }: Listener,
  teams: string[] | "unknown",
  audiences: Occasion["audiences"],
): Occasion["audiences"][number] | undefined {
  return audiences.find(({ reason, kind, hashes }) => {
    if (!reasons.includes(reason)) {
      return false;
    }

    switch (kind) {
      case "user":
        return hashes.has(user);
      case "login":
        return hashes.has(login);
      case "team":
        return teams === "unknown" ? hashes.size > 0 : teams.some((team) => hashes.has(team));
    }
  });
}

const failingConclusions = ["failure", "timed_out", "startup_failure"];

/** A delivery's audiences, by priority. A phone in two of them is notified only for the first. */
function audiencesOf(event: string, payload: Payload): Audience[] {
  const { pull_request: pull, issue, comment, review, check_suite: suite } = payload;

  switch (`${event}.${payload.action ?? ""}`) {
    case "pull_request.review_requested":
      // GitHub sends one delivery for each person or team.
      return [user("review_requested", payload.requested_reviewer?.id), requestedTeam(payload)];
    case "pull_request.opened":
      return [mentions(pull?.body)];
    case "pull_request_review.submitted":
      return [mentions(review?.body), user("review", pull?.user?.id)];
    case "pull_request_review_comment.created":
      // GitHub also sends a `pull_request_review` delivery for each diff comment, and that delivery
      // notifies the author.
      return [mentions(comment?.body)];
    case "issue_comment.created": {
      // GitHub sends `issue_comment` for comments on issues and on pull requests. It sets
      // `issue.pull_request` only for a pull request.
      const author = issue?.pull_request === undefined ? undefined : issue.user?.id;

      return [mentions(comment?.body), user("comment", author)];
    }

    case "check_suite.completed":
      return failingConclusions.includes(suite?.conclusion ?? "")
        ? [user("checks_failed", payload.sender?.id)]
        : [];
    default:
      return [];
  }
}

function detailOf(event: string, payload: Payload): Detail {
  const comment = payload.comment?.id;
  const review = payload.review?.id;

  if (event === "issue_comment" && comment !== undefined) {
    return { comment };
  }

  if (event === "pull_request_review_comment" && comment !== undefined) {
    return { reviewComment: comment };
  }

  if (event === "pull_request_review" && review !== undefined) {
    return { review };
  }

  return {};
}

function user(reason: AlertReason, id: number | undefined): Audience {
  return { reason, kind: "user", names: id === undefined ? [] : [String(id)] };
}

function requestedTeam(payload: Payload): Audience {
  const organization = payload.organization?.login;
  const team = payload.requested_team?.slug;
  const named = organization !== undefined && team !== undefined;

  return {
    reason: "team_review_requested",
    kind: "team",
    names: named ? [`${organization}/${team}`] : [],
  };
}

function mentions(body: string | null | undefined): Audience {
  return { reason: "mention", kind: "login", names: mentionedLogins(body ?? "") };
}

/**
 * Returns the logins that the Markdown in `text` mentions, lowercased and without repeats. Like
 * GitHub, the function skips code, links, email addresses, and team mentions (`@acme/reviewers`).
 */
export function mentionedLogins(text: string): string[] {
  // Parsing a long text takes tens of milliseconds, so parse only a text that contains an
  // `@login`. Most don't.
  if (text.search(mention) === -1) {
    return [];
  }

  const found = prose(fromMarkdown(text)).matchAll(mention);

  return [...new Set(Array.from(found, (match) => (match.groups?.["login"] ?? "").toLowerCase()))];
}

/** Matches an `@login` that isn't part of an email address, a URL, or a team's name. */
const mention =
  /(?<![a-z\d\/])@(?<login>[a-z\d]+(?:[\-_][a-z\d]+)*)(?![a-z\d]|[\-_][a-z\d]|\/[a-z\d])/giv;

/**
 * Returns the text in `node` that GitHub reads mentions from, with each text node on its own line.
 *
 * shortcut: skips HTML blocks, so it misses a mention between a tag such as `<details>` and the
 * next blank line. If those mentions matter, render the text to HTML and read mentions from the
 * HTML.
 */
function prose(node: Nodes): string {
  if (node.type === "text") {
    return node.value;
  }

  if (node.type === "link" || node.type === "linkReference" || !("children" in node)) {
    return "";
  }

  return node.children.map(prose).join("\n");
}

/** The least time between two silent pushes to one phone. */
export const silentPushSeconds = 20 * 60;

/**
 * Whether to wake a phone for a change to a pull request's state. "later" means the relay woke
 * the phone too recently, and has to send one silent push when the wait ends.
 */
export function silentPush(phone: Phone, now: number): "now" | "later" | "never" {
  if (!StateReason.options.some((reason) => phone.reasons.includes(reason))) {
    return "never";
  }

  return now >= phone.silentPushAt + silentPushSeconds ? "now" : "later";
}

import { assert, describe, expect, it } from "vitest";
import {
  mentionedLogins,
  nameHash,
  pushPlan,
  PushReason,
  silentPush,
  type Listener,
  type Phone,
} from "../src/notify";

/** A GitHub user, as a delivery names one. */
type User = { id: number; login: string };

const ann: User = { id: 1, login: "Ann" };
const bob: User = { id: 2, login: "bob" };

/** The phone of a user in the team `acme/reviewers`, with every reason on. */
async function phoneOf({ id, login }: User, changes: Partial<Phone> = {}): Promise<Phone> {
  return {
    token: `token-${login}`,
    environment: "production",
    user: await nameHash("user", String(id)),
    login: await nameHash("login", login),
    teams: [await nameHash("team", "acme/reviewers")],
    ignored: [],
    reasons: [...PushReason.options],
    expiresOn: 30,
    silentPushAt: 0,
    silentPushOwed: false,
    ...changes,
  };
}

/** The notifications that a delivery causes, each as `<token> <reason>`. */
async function alerts(event: string, payload: object, phones?: Phone[]): Promise<string[]> {
  const plan = await pushPlan(
    event,
    { repository: { id: 7, full_name: "Acme/Site" }, organization: { login: "Acme" }, ...payload },
    phones ?? [await phoneOf(ann), await phoneOf(bob)],
  );
  assert(plan.action === "send", "the delivery sends nothing");

  return plan.alerts.map(({ phone, reason }) => `${phone.token} ${reason}`);
}

const pull = { number: 5, user: ann, body: null };

describe("nameHash", () => {
  it("is the SHA-256 of the kind and the lowercased name", async () => {
    // printf 'team:acme/reviewers' | shasum -a 256
    expect(await nameHash("team", "Acme/Reviewers")).toBe(
      "cf356384cd0e71aacf27fab41e3e08766eab28dc484369bc10e5208547b68ae9",
    );
  });
});

describe("a review request", () => {
  it("notifies the requested reviewer", async () => {
    const payload = {
      action: "review_requested",
      pull_request: pull,
      requested_reviewer: bob,
      sender: ann,
    };
    expect(await alerts("pull_request", payload)).toEqual(["token-bob review_requested"]);
  });

  it("notifies the requested team, except the member who made the request", async () => {
    const payload = {
      action: "review_requested",
      pull_request: pull,
      requested_team: { slug: "reviewers" },
      sender: ann,
    };
    expect(await alerts("pull_request", payload)).toEqual(["token-bob team_review_requested"]);
    expect(
      await alerts("pull_request", { ...payload, requested_team: { slug: "writers" } }),
    ).toEqual([]);
  });

  it("does not match a team hash that is really another person's user hash", async () => {
    const payload = {
      action: "review_requested",
      pull_request: pull,
      requested_reviewer: bob,
      sender: ann,
    };
    const eve = await phoneOf(
      { id: 3, login: "eve" },
      { teams: [await nameHash("user", String(bob.id))] },
    );
    expect(await alerts("pull_request", payload, [eve])).toEqual([]);
  });

  it("skips a phone whose user ignores the repository, even when the name differs in case", async () => {
    const payload = {
      action: "review_requested",
      pull_request: { number: 5 },
      requested_reviewer: bob,
    };
    const ignoring = await phoneOf(bob, { ignored: [await nameHash("repository", "acme/site")] });
    const other = await phoneOf(bob, { ignored: [await nameHash("repository", "acme/docs")] });

    expect(await alerts("pull_request", payload, [ignoring])).toEqual([]);
    expect(await alerts("pull_request", payload, [other])).toEqual(["token-bob review_requested"]);
  });

  it("skips a phone that has the reason turned off", async () => {
    const payload = {
      action: "review_requested",
      pull_request: pull,
      requested_reviewer: bob,
      sender: ann,
    };
    const phone = await phoneOf(bob, { reasons: ["team_review_requested", "mention"] });
    expect(await alerts("pull_request", payload, [phone])).toEqual([]);
  });
});

describe("a submitted review", () => {
  const review = { id: 91, user: bob, body: "Looks good" };

  it("notifies the pull request's author, and includes the review's ID", async () => {
    const phone = await phoneOf(ann);
    const payload = {
      action: "submitted",
      repository: { id: 7, full_name: "Acme/Site" },
      pull_request: pull,
      review,
      sender: bob,
    };
    expect(await pushPlan("pull_request_review", payload, [phone])).toEqual({
      action: "send",
      alerts: [{ phone, repository: 7, number: 5, reason: "review", detail: { review: 91 } }],
      notices: [],
      silent: true,
    });
  });

  it("does not notify an author who reviews their own pull request", async () => {
    const payload = { action: "submitted", pull_request: pull, review, sender: ann };
    expect(await alerts("pull_request_review", payload)).toEqual([]);
  });

  it("notifies nobody when it is edited", async () => {
    const payload = { action: "edited", pull_request: pull, review, sender: bob };
    expect(await alerts("pull_request_review", payload)).toEqual([]);
  });
});

describe("a new comment", () => {
  const comment = { id: 81, user: bob, body: "Why?" };
  const onPullRequest = { number: 5, user: ann, pull_request: { url: "https://github.test" } };

  it("in the conversation notifies the author and puts the comment's ID in `comment`", async () => {
    const phone = await phoneOf(ann);
    const payload = {
      action: "created",
      repository: { id: 7, full_name: "Acme/Site" },
      issue: onPullRequest,
      comment,
      sender: bob,
    };
    expect(await pushPlan("issue_comment", payload, [phone])).toEqual({
      action: "send",
      alerts: [{ phone, repository: 7, number: 5, reason: "comment", detail: { comment: 81 } }],
      notices: [],
      silent: false,
    });
  });

  it("on the diff notifies only the people it mentions and puts the comment's ID in `reviewComment`", async () => {
    const phone = await phoneOf(ann);
    const payload = {
      action: "created",
      repository: { id: 7, full_name: "Acme/Site" },
      pull_request: pull,
      comment,
      sender: bob,
    };
    expect(await alerts("pull_request_review_comment", payload, [phone])).toEqual([]);

    const mention = { ...payload, comment: { ...comment, body: "@ann why?" } };
    expect(await pushPlan("pull_request_review_comment", mention, [phone])).toEqual({
      action: "send",
      alerts: [
        { phone, repository: 7, number: 5, reason: "mention", detail: { reviewComment: 81 } },
      ],
      notices: [],
      silent: false,
    });
  });

  it("does not notify an author who comments", async () => {
    const payload = { action: "created", issue: onPullRequest, comment, sender: ann };
    expect(await alerts("issue_comment", payload)).toEqual([]);
  });

  it("sends only a mention when it mentions the author", async () => {
    const payload = {
      action: "created",
      issue: onPullRequest,
      comment: { ...comment, body: "@ann why?" },
      sender: bob,
    };
    expect(await alerts("issue_comment", payload)).toEqual(["token-Ann mention"]);
  });

  it("sends a comment notification when a mentioned author has mentions turned off", async () => {
    const payload = {
      action: "created",
      issue: onPullRequest,
      comment: { ...comment, body: "@ann why?" },
      sender: bob,
    };
    const phone = await phoneOf(ann, { reasons: ["comment"] });
    expect(await alerts("issue_comment", payload, [phone])).toEqual(["token-Ann comment"]);
  });

  it("notifies only the mentioned people when it's on an issue", async () => {
    const issue = { number: 6, user: ann };
    const payload = { action: "created", issue, comment, sender: bob };
    expect(await alerts("issue_comment", payload)).toEqual([]);
    expect(
      await alerts("issue_comment", { ...payload, comment: { ...comment, body: "cc @Ann" } }),
    ).toEqual(["token-Ann mention"]);
  });
});

describe("a mention", () => {
  it("in a description or a review notifies the people mentioned, except the writer", async () => {
    const opened = {
      action: "opened",
      pull_request: { ...pull, body: "For @bob, from @ann" },
      sender: ann,
    };
    expect(await alerts("pull_request", opened)).toEqual(["token-bob mention"]);

    const review = {
      action: "submitted",
      pull_request: pull,
      review: { id: 91, body: "@ann and @bob" },
      sender: bob,
    };
    expect(await alerts("pull_request_review", review)).toEqual(["token-Ann mention"]);
  });

  it.each([
    ["@bob", ["bob"]],
    ["Thanks @Bob, and (@ann)!", ["bob", "ann"]],
    ["@bob @bob", ["bob"]],
    ["@bob's idea, @ann-lee. @jo_acme", ["bob", "ann-lee", "jo_acme"]],
    ["*@bob* _@ann_", ["bob", "ann"]],
    ["@bob- and @ann_", ["bob", "ann"]],
    ["mail bob@example.com", []],
    ["ask @acme/reviewers", []],
    ["see https://example.com/@bob", []],
    ["`@bob` and\n```swift\n@ann\n```\n@jo", ["jo"]],
    ["``a ` @bob`` and\n~~~\n@ann\n~~~\n@jo", ["jo"]],
    ["An example:\n\n    @bob\n\n@ann", ["ann"]],
    ["[@bob](https://example.com/bob) and [@ann][1]\n\n[1]: https://example.com/ann", []],
    ["<!-- @bob -->\n\n@ann", ["ann"]],
    ["> @bob wrote\n\n- thanks,\n  @ann", ["bob", "ann"]],
    ["", []],
  ])("in %j names %j", (text, logins) => {
    expect(mentionedLogins(text)).toEqual(logins);
  });
});

describe("a finished check suite", () => {
  const payload = {
    action: "completed",
    check_suite: { conclusion: "failure", pull_requests: [{ number: 5 }] },
    sender: ann,
  };

  it.each(["failure", "timed_out", "startup_failure"])(
    "that ends in %s notifies who pushed the commit",
    async (conclusion) => {
      const suite = { ...payload.check_suite, conclusion };
      expect(await alerts("check_suite", { ...payload, check_suite: suite })).toEqual([
        "token-Ann checks_failed",
      ]);
    },
  );

  it.each(["success", "cancelled", "neutral", null])(
    "that ends in %s notifies nobody",
    async (conclusion) => {
      const suite = { ...payload.check_suite, conclusion };
      expect(await alerts("check_suite", { ...payload, check_suite: suite })).toEqual([]);
    },
  );

  it("notifies nobody when its list of pull requests is empty", async () => {
    const suite = { conclusion: "failure", pull_requests: [] };
    expect(await alerts("check_suite", { ...payload, check_suite: suite })).toEqual([]);
  });
});

describe("a change to a pull request's state", () => {
  it.each([
    ["pull_request", "synchronize", true],
    ["pull_request_review", "dismissed", true],
    ["check_suite", "completed", true],
    ["check_suite", "requested", false],
    ["status", undefined, true],
    ["issue_comment", "created", false],
    ["check_run", "completed", false],
  ])("%s %s calls for a silent push: %s", async (event, action, silent) => {
    expect(await pushPlan(event, { action }, [])).toMatchObject({ action: "send", silent });
  });
});

describe("a removed member", () => {
  it.each([
    ["organization", { action: "member_removed", membership: { user: bob } }],
    ["member", { action: "removed", member: bob }],
  ])("in a delivery of %s has their phones deleted", async (event, payload) => {
    expect(await pushPlan(event, payload, [])).toEqual({
      action: "forget",
      user: await nameHash("user", "2"),
    });
  });

  it("is not a member who was added", async () => {
    const plan = await pushPlan("member", { action: "added", member: bob }, []);
    expect(plan.action).toBe("send");
  });
});

describe("a connected client", () => {
  /** Builds a listener for this user, with every reason on by default. */
  async function listenerOf({ id, login }: User, reasons = PushReason.options): Promise<Listener> {
    return {
      user: await nameHash("user", String(id)),
      login: await nameHash("login", login),
      reasons,
    };
  }

  /** Returns the notice that `pushPlan` produces for each listener, in the order of `listeners`. */
  async function notices(event: string, payload: object, listeners: Listener[]): Promise<unknown> {
    const plan = await pushPlan(
      event,
      {
        repository: { id: 7, full_name: "Acme/Site" },
        organization: { login: "Acme" },
        ...payload,
      },
      [],
      listeners,
    );
    assert(plan.action === "send", "the delivery sends nothing");

    return plan.notices;
  }

  const comment = {
    action: "created",
    issue: { number: 5, user: ann, pull_request: { url: "https://github.test" } },
    comment: { id: 81, body: "Why, @ann?" },
    sender: bob,
  };

  it("gets a notice for its user, unless its user caused the delivery", async () => {
    const listeners = [await listenerOf(ann), await listenerOf(bob)];

    expect(await notices("issue_comment", comment, listeners)).toEqual([
      { repository: 7, number: 5, reason: "mention", detail: { comment: 81 } },
      undefined,
    ]);
  });

  it("gets the first reason that it has turned on", async () => {
    const listeners = [await listenerOf(ann, ["comment"]), await listenerOf(ann, ["review"])];

    expect(await notices("issue_comment", comment, listeners)).toEqual([
      { repository: 7, number: 5, reason: "comment", detail: { comment: 81 } },
      undefined,
    ]);
  });

  it("gets a notice with the team's name for every team review request, because the relay doesn't know its user's teams", async () => {
    const request = { action: "review_requested", pull_request: pull, sender: ann };
    const listeners = [await listenerOf(ann), await listenerOf(bob)];

    expect(
      await notices("pull_request", { ...request, requested_team: { slug: "writers" } }, listeners),
    ).toEqual([
      undefined,
      {
        repository: 7,
        number: 5,
        reason: "team_review_requested",
        detail: {},
        team: "Acme/writers",
      },
    ]);
    expect(
      await notices("pull_request", { ...request, requested_reviewer: bob }, listeners),
    ).toEqual([undefined, { repository: 7, number: 5, reason: "review_requested", detail: {} }]);
    expect(
      await notices("pull_request", { ...request, requested_reviewer: { id: 3 } }, listeners),
    ).toEqual([undefined, undefined]);
  });
});

describe("a payload of another shape", () => {
  it.each([[undefined], [[]], [{ sender: "ann" }]])("%j notifies nobody", async (payload) => {
    const plan = await pushPlan("pull_request", payload, [await phoneOf(ann)]);
    expect(plan).toMatchObject({ action: "send", alerts: [] });
  });
});

describe("silentPush", () => {
  it.each(["ready_to_merge", "new_commits", "conflicts"] as const)(
    "wakes a phone with %s on, once every 20 minutes",
    async (reason) => {
      const phone = await phoneOf(ann, { reasons: [reason], silentPushAt: 10_000 });
      expect(silentPush(phone, 10_000 + 20 * 60 - 1)).toBe("later");
      expect(silentPush(phone, 10_000 + 20 * 60)).toBe("now");
    },
  );

  it("never wakes a phone that has all three reasons turned off", async () => {
    expect(silentPush(await phoneOf(ann, { reasons: ["review"] }), 10_000)).toBe("never");
  });
});

import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env, exports } from "cloudflare:workers";
import { sign } from "@octokit/webhooks-methods";
import { afterEach, assert, describe, expect, it, vi } from "vitest";
import { nameHash } from "../src/notify";
import { newInvite } from "./invite";

const credentials = {
  appID: 42,
  clientID: "Iv1.client",
  clientSecret: "client-secret",
  webhookSecret: "webhook-secret",
};

let next = 0x5000;
async function registeredTenant(): Promise<string> {
  next += 1;
  const tenant = next.toString(16).padStart(32, "0");
  await exports.default.fetch(`https://relay.test/tenants/${tenant}`, {
    method: "PUT",
    body: JSON.stringify({ ...credentials, invite: await newInvite() }),
  });

  return tenant;
}

/** A push that the relay sent to Apple. `reason` is "silent" for a silent push. */
type Sent = { token: string; reason: string; authorization: string };

/** The HTTP statuses that `GET /user` and Apple respond with. */
type Answers = { user?: number; apple?: number };

/**
 * Stands in for GitHub and Apple. Every GitHub token belongs to Ann, who can see repository 7.
 * Returns the pushes that the relay sent.
 */
function gitHubAndApple({ user = 200, apple = 200 }: Answers = {}): Sent[] {
  const sent: Sent[] = [];
  const headers = { date: new Date().toUTCString() };
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    const request = new Request(input, init);
    const url = new URL(request.url);
    if (url.hostname === "api.push.apple.com") {
      const { hermes } = await request.json<{ hermes: { reason?: string } }>();
      sent.push({
        token: url.pathname.replace("/3/device/", ""),
        reason: hermes.reason ?? "silent",
        authorization: request.headers.get("authorization") ?? "",
      });

      return new Response(null, { status: apple });
    }

    switch (url.pathname) {
      case "/login/oauth/access_token":
        return Response.json(
          {
            access_token: "ghu_access",
            expires_in: 28800,
            refresh_token: "ghr_new",
            refresh_token_expires_in: 15897600,
            token_type: "bearer",
            scope: "",
          },
          { headers },
        );
      case "/user":
        return Response.json({ id: 1, login: "Ann" }, { status: user, headers });
      case "/user/installations":
        return Response.json({ total_count: 1, installations: [{ id: 99 }] }, { headers });
      default:
        return Response.json(
          { total_count: 1, repositories: [{ id: 7, full_name: "acme/site" }] },
          { headers },
        );
    }
  });

  return sent;
}

const registration = {
  token: "ab12",
  environment: "production",
  teams: ["c".repeat(64)],
  ignored: ["d".repeat(64)],
  reasons: ["review", "conflicts"],
};

/**
 * Says hello on a new socket, with `parts` added to the hello. Returns the array that collects
 * the socket's messages. It contains the session message at first, and each later message is
 * appended as it arrives.
 */
async function listen(tenant: string, parts: object): Promise<unknown[]> {
  const response = await exports.default.fetch(`https://relay.test/t/${tenant}/connect`, {
    headers: { upgrade: "websocket" },
  });
  const socket = response.webSocket;
  assert(socket !== null, "the relay opened no socket");
  const messages: unknown[] = [];
  socket.addEventListener("message", (event) => {
    messages.push(JSON.parse(String(event.data)));
  });
  socket.accept();
  socket.send(JSON.stringify({ type: "hello", refreshToken: "ghr_old", ...parts }));
  await vi.waitFor(() => {
    expect(messages).toHaveLength(1);
  });

  return messages;
}

/** Waits for the event message that follows the session message. */
async function nextEvent(messages: unknown[]): Promise<unknown> {
  await vi.waitFor(() => {
    expect(messages).toHaveLength(2);
  });

  return messages[1];
}

/** Says hello on a new socket, and returns the session message. */
async function hello(tenant: string, push?: object): Promise<unknown> {
  return (await listen(tenant, { push }))[0];
}

async function deliver(tenant: string, event: string, payload: object): Promise<void> {
  const body = JSON.stringify(payload);
  const response = await exports.default.fetch(`https://relay.test/hook/${tenant}`, {
    method: "POST",
    headers: {
      "x-github-event": event,
      "x-github-delivery": "delivery-1",
      "x-hub-signature-256": await sign(credentials.webhookSecret, body),
    },
    body,
  });
  expect(response.status).toBe(202);
}

async function rows(tenant: string): Promise<Record<string, SqlStorageValue>[]> {
  return await runInDurableObject(env.TENANT.getByName(tenant), (_instance, { storage }) => {
    const created = storage.sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'phone'");

    return created.toArray().length === 0
      ? []
      : storage.sql.exec("SELECT * FROM phone ORDER BY token").toArray();
  });
}

const review = {
  action: "submitted",
  repository: { id: 7, full_name: "acme/site" },
  pull_request: { number: 5, user: { id: 1 } },
  review: { id: 91, body: null },
  sender: { id: 2 },
};
const synchronize = {
  action: "synchronize",
  repository: { id: 7, full_name: "acme/site" },
  pull_request: { number: 5, user: { id: 1 } },
  sender: { id: 1 },
};

const day = 24 * 60 * 60;

/** Moves the clock forward by `seconds`. */
function pass(seconds: number): void {
  const later = Date.now() + seconds * 1000;
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(later);
}

afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

describe("a phone that asks for notifications", () => {
  it("is stored as hashes, with its expiry day", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();

    expect(await hello(tenant, registration)).toMatchObject({ type: "session", push: true });

    expect(await rows(tenant)).toEqual([
      {
        token: "ab12",
        environment: "production",
        user: await nameHash("user", "1"),
        login: await nameHash("login", "ann"),
        teams: JSON.stringify(registration.teams),
        ignored: JSON.stringify(registration.ignored),
        reasons: '["review","conflicts"]',
        expires_on: Math.floor(Date.now() / 1000 / day) + 30,
        silent_push_at: 0,
        silent_push_owed: 0,
      },
    ]);
  });

  it("replaces its row with each hello, and a hello without a push part doesn't change it", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    await hello(tenant, registration);
    await hello(tenant, { ...registration, reasons: ["mention"], environment: "sandbox" });
    await hello(tenant);

    expect(await rows(tenant)).toMatchObject([
      { token: "ab12", reasons: '["mention"]', environment: "sandbox" },
    ]);
  });

  it("is deleted when it asks for no reasons", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    await hello(tenant, registration);
    await hello(tenant, { ...registration, token: "cd34" });
    await hello(tenant, { ...registration, reasons: [] });

    expect(await rows(tenant)).toMatchObject([{ token: "cd34" }]);
  });

  it("still gets its session when `GET /user` fails", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple({ user: 503 });

    expect(await hello(tenant, registration)).toMatchObject({ refreshToken: "ghr_new" });

    expect(await rows(tenant)).toEqual([]);
  });

  it("is not stored by a relay with no Apple key", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    await runInDurableObject(env.TENANT.getByName(tenant), (instance) => {
      Reflect.set(instance, "env", { ...env, APNS_KEY: "" });
    });

    expect(await hello(tenant, registration)).toMatchObject({ type: "session", push: false });

    expect(await rows(tenant)).toEqual([]);
  });
});

describe("a client that asks for reasons", () => {
  it("gets the reason in an event that notifies its user", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    const messages = await listen(tenant, { notify: { reasons: ["review"] } });
    expect(messages[0]).toMatchObject({ type: "session", notify: true });

    await deliver(tenant, "pull_request_review", review);

    expect(await nextEvent(messages)).toMatchObject({
      type: "event",
      event: "pull_request_review",
      notify: { repository: 7, number: 5, reason: "review", review: 91 },
      payload: review,
    });
  });

  it("gets an event without a `notify` field when it turned off the delivery's reason", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    const messages = await listen(tenant, { notify: { reasons: ["comment"] } });

    await deliver(tenant, "pull_request_review", review);

    expect(await nextEvent(messages)).toEqual({
      type: "event",
      event: "pull_request_review",
      delivery: "delivery-1",
      payload: review,
    });
  });

  it("gets `notify: true` in its session from a relay with no Apple key", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    await runInDurableObject(env.TENANT.getByName(tenant), (instance) => {
      Reflect.set(instance, "env", { ...env, APNS_KEY: "" });
    });

    expect(await hello(tenant)).toMatchObject({ type: "session", push: false, notify: true });
  });

  it("gets `notify: false` in its session, and events without a `notify` field, when `GET /user` fails", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple({ user: 503 });
    const messages = await listen(tenant, { notify: { reasons: ["review"] } });
    expect(messages[0]).toMatchObject({ type: "session", notify: false });

    await deliver(tenant, "pull_request_review", review);

    expect(await nextEvent(messages)).not.toHaveProperty("notify");
  });
});

describe("a stored phone", () => {
  it("is sent a notification, signed with one token across deliveries", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    await hello(tenant, { ...registration, reasons: ["review"] });

    await deliver(tenant, "pull_request_review", review);
    await deliver(tenant, "pull_request_review", review);

    expect(sent).toMatchObject([
      { token: "ab12", reason: "review" },
      { token: "ab12", reason: "review" },
    ]);
    expect(sent[0]?.authorization).toBe(sent[1]?.authorization);
  });

  it("is skipped when a delivery comes from a repository that its user ignores", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    const ignored = [await nameHash("repository", "acme/site")];
    await hello(tenant, { ...registration, ignored, reasons: ["review"] });

    await deliver(tenant, "pull_request_review", review);

    expect(sent).toEqual([]);
  });

  it("is deleted when its user is removed, and other users' phones stay", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    await hello(tenant, registration);

    await deliver(tenant, "organization", {
      action: "member_removed",
      membership: { user: { id: 2 } },
    });
    expect(await rows(tenant)).toHaveLength(1);

    await deliver(tenant, "organization", {
      action: "member_removed",
      membership: { user: { id: 1 } },
    });
    expect(await rows(tenant)).toEqual([]);
  });

  it("is deleted when Apple says its token is dead, and kept after another failure", async () => {
    vi.spyOn(console, "log").mockReturnValue(undefined);
    const tenant = await registeredTenant();
    gitHubAndApple({ apple: 503 });
    await hello(tenant, registration);
    await deliver(tenant, "pull_request_review", review);
    expect(await rows(tenant)).toHaveLength(1);

    gitHubAndApple({ apple: 410 });
    await deliver(tenant, "pull_request_review", review);

    expect(await rows(tenant)).toEqual([]);
  });

  it("is deleted, and sent nothing, once its last day has passed", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    await hello(tenant, registration);

    pass(31 * day);
    await deliver(tenant, "pull_request_review", review);

    expect(sent).toEqual([]);
    expect(await rows(tenant)).toEqual([]);
  });

  it("is deleted by the alarm when no delivery comes", async () => {
    const tenant = await registeredTenant();
    gitHubAndApple();
    await hello(tenant, registration);

    pass(31 * day);
    await runDurableObjectAlarm(env.TENANT.getByName(tenant));

    expect(await rows(tenant)).toEqual([]);
  });

  it("is deleted with its tenant", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    await hello(tenant, registration);
    await deliver(tenant, "pull_request_review", review);

    await deliver(tenant, "installation", { action: "deleted" });

    expect(sent).toHaveLength(2);
    expect(await rows(tenant)).toEqual([]);
  });
});

describe("silent pushes", () => {
  const alarm = async (tenant: string): Promise<number | null> =>
    await runInDurableObject(
      env.TENANT.getByName(tenant),
      async (_instance, state) => await state.storage.getAlarm(),
    );

  it("go out once, and once more after 20 minutes if any were held back", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    pass(0);
    await hello(tenant, registration);

    await deliver(tenant, "pull_request", synchronize);
    const first = Date.now();
    await deliver(tenant, "pull_request", synchronize);
    await deliver(tenant, "status", { repository: { id: 7, full_name: "acme/site" } });
    expect(sent.map(({ reason }) => reason)).toEqual(["silent"]);
    expect(await alarm(tenant)).toBe((Math.floor(first / 1000) + 20 * 60) * 1000);

    pass(20 * 60);
    await runDurableObjectAlarm(env.TENANT.getByName(tenant));
    expect(sent.map(({ reason }) => reason)).toEqual(["silent", "silent"]);

    pass(20 * 60);
    await runDurableObjectAlarm(env.TENANT.getByName(tenant));
    expect(sent).toHaveLength(2);
  });

  it("still wait 20 minutes after the phone reconnects", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    await hello(tenant, registration);
    await deliver(tenant, "pull_request", synchronize);
    await hello(tenant, registration);

    await deliver(tenant, "pull_request", synchronize);

    expect(sent).toHaveLength(1);
  });

  it("skip a phone that turned the state reasons off while a silent push was held back", async () => {
    const tenant = await registeredTenant();
    const sent = gitHubAndApple();
    await hello(tenant, registration);
    await deliver(tenant, "pull_request", synchronize);
    await deliver(tenant, "pull_request", synchronize);
    await hello(tenant, { ...registration, reasons: ["review"] });

    pass(20 * 60);
    await runDurableObjectAlarm(env.TENANT.getByName(tenant));

    expect(sent).toHaveLength(1);
    expect(await rows(tenant)).toMatchObject([{ silent_push_owed: 0 }]);
  });
});

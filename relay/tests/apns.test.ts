import { env } from "cloudflare:workers";
import { decode, verify } from "hono/utils/jwt/jwt";
import { afterEach, assert, describe, expect, it, vi } from "vitest";
import { z } from "zod";
import { apnsConfig, providerToken, sendPush, type Push } from "../src/apns";
import type { Phone } from "../src/notify";

const phone: Phone = {
  token: "ab12",
  environment: "production",
  user: "user-hash",
  login: "login-hash",
  teams: [],
  ignored: [],
  reasons: [],
  expiresOn: 0,
  silentPushAt: 0,
  silentPushOwed: false,
};

const alert: Push = {
  kind: "alert",
  phone,
  repository: 7,
  number: 5,
  reason: "comment",
  detail: { comment: 81 },
};

/** A request the relay sent to Apple. */
type Sent = { url: string; headers: Record<string, string>; body: unknown };

/** Stands in for Apple, and gives every push the same response. Returns the requests it got. */
function apple(status = 200, reason?: string): Sent[] {
  const sent: Sent[] = [];
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    const request = new Request(input, init);
    sent.push({
      url: request.url,
      headers: Object.fromEntries(request.headers),
      body: await request.json(),
    });

    return reason === undefined
      ? new Response(null, { status })
      : Response.json({ reason }, { status });
  });

  return sent;
}

afterEach(() => vi.restoreAllMocks());

describe("apnsConfig", () => {
  it("needs all three secrets", () => {
    expect(apnsConfig(env)).toMatchObject({
      keyID: "KEY1234567",
      teamID: "TEAM123456",
      topic: "com.coderinserepeat.hermes",
    });
    for (const name of ["APNS_KEY", "APNS_KEY_ID", "APNS_TEAM_ID"]) {
      expect(apnsConfig({ ...env, [name]: undefined })).toBeUndefined();
      expect(apnsConfig({ ...env, [name]: "" })).toBeUndefined();
    }
  });
});

describe("providerToken", () => {
  const config = apnsConfig(env);
  assert(config !== undefined, "the tests have no Apple key");

  it("is an ES256 token that names the key and the team", async () => {
    const { jwt } = await providerToken(config, undefined, 1000);

    expect(decode(jwt)).toEqual({
      header: { alg: "ES256", kid: "KEY1234567" },
      payload: { iss: "TEAM123456", iat: 1000 },
    });
    // Hono derives the public key from the private key.
    expect(await verify(jwt, config.key, "ES256")).toBeTruthy();
  });

  it("is reused for 50 minutes", async () => {
    const first = await providerToken(config, undefined, 1000);

    expect(await providerToken(config, first, 1000 + 50 * 60 - 1)).toBe(first);
    expect(await providerToken(config, first, 1000 + 50 * 60)).toMatchObject({
      issuedAt: 1000 + 50 * 60,
    });
  });

  it("fails when the key is not a .p8 key", async () => {
    await expect(providerToken({ ...config, key: "nonsense" }, undefined, 1000)).rejects.toThrow();
  });
});

describe("sendPush", () => {
  it("sends a notification that contains only IDs and fixed text", async () => {
    const sent = apple();

    expect(await sendPush("com.example.app", "the-jwt", alert, 1000)).toBe("sent");

    expect(sent).toHaveLength(1);
    expect(sent[0]?.url).toBe("https://api.push.apple.com/3/device/ab12");
    expect(sent[0]?.headers).toMatchObject({
      authorization: "bearer the-jwt",
      "apns-topic": "com.example.app",
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-expiration": String(1000 + 24 * 60 * 60),
      "apns-collapse-id": "7/5/comment",
    });
    expect(sent[0]?.body).toEqual({
      aps: {
        alert: { title: "New comment", body: "Open Hermes to see it." },
        sound: "default",
        "mutable-content": 1,
        "thread-id": "7/5",
      },
      hermes: { repository: 7, number: 5, reason: "comment", comment: 81, user: "user-hash" },
    });
  });

  it("includes the ID of a review or a diff comment, and omits it for failed checks", async () => {
    const sent = apple();

    await sendPush("app", "jwt", { ...alert, reason: "review", detail: { review: 91 } }, 1000);
    const mention: Push = { ...alert, reason: "mention", detail: { reviewComment: 82 } };
    await sendPush("app", "jwt", mention, 1000);
    await sendPush("app", "jwt", { ...alert, reason: "checks_failed", detail: {} }, 1000);

    const common = { repository: 7, number: 5, user: "user-hash" };
    expect(sent.map(({ body }) => z.object({ hermes: z.unknown() }).parse(body).hermes)).toEqual([
      { ...common, reason: "review", review: 91 },
      { ...common, reason: "mention", reviewComment: 82 },
      { ...common, reason: "checks_failed" },
    ]);
  });

  it("sends a silent push, to the sandbox for a development build", async () => {
    const sent = apple();
    const push: Push = { kind: "silent", phone: { ...phone, environment: "sandbox" } };

    expect(await sendPush("com.example.app", "the-jwt", push, 1000)).toBe("sent");

    expect(sent[0]?.url).toBe("https://api.sandbox.push.apple.com/3/device/ab12");
    expect(sent[0]?.headers).toMatchObject({
      "apns-push-type": "background",
      "apns-priority": "5",
    });
    expect(sent[0]?.body).toEqual({
      aps: { "content-available": 1 },
      hermes: { user: "user-hash" },
    });
  });

  it.each([
    [410, "Unregistered", "dead"],
    [410, undefined, "dead"],
    [400, "BadDeviceToken", "dead"],
    [400, "Unregistered", "dead"],
    [400, "BadTopic", "dropped"],
    [403, "InvalidProviderToken", "dropped"],
    [503, undefined, "dropped"],
  ])("after a %s %s response from Apple, returns %s", async (status, reason, outcome) => {
    apple(status, reason);
    const printed = vi.spyOn(console, "log").mockReturnValue(undefined);

    expect(await sendPush("app", "jwt", alert, 1000)).toBe(outcome);

    expect(printed.mock.calls).toEqual([
      [`Apple rejected a push:${String(status)} ${reason ?? "no reason"}`],
    ]);
  });

  it("drops a push when it can't reach Apple, and keeps the device token out of the log", async () => {
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new Error("no route to /3/device/ab12"));
    const printed = vi.spyOn(console, "log").mockReturnValue(undefined);

    expect(await sendPush("app", "jwt", alert, 1000)).toBe("dropped");

    expect(JSON.stringify(printed.mock.calls)).not.toContain("ab12");
  });
});

import { describe, expect, it } from "vitest";
import {
  CodeChallenge,
  CodeVerifier,
  expiredCloseCode,
  expiry,
  hello,
  type Session,
} from "../src/session";

describe("hello", () => {
  it("reads the refresh token from a hello", () => {
    expect(hello('{"type":"hello","refreshToken":"ghr_abc"}')).toEqual({
      refreshToken: "ghr_abc",
      organization: undefined,
      notify: [],
    });
  });

  it("reads the organization the client names", () => {
    expect(hello('{"type":"hello","refreshToken":"ghr_abc","organization":"acme-inc"}')).toEqual({
      refreshToken: "ghr_abc",
      organization: "acme-inc",
      notify: [],
    });
  });

  it.each([
    ["not JSON", "hello"],
    ["another type", '{"type":"ping","refreshToken":"ghr_abc"}'],
    ["no token", '{"type":"hello"}'],
    ["an empty token", '{"type":"hello","refreshToken":""}'],
    ["a token that is not text", '{"type":"hello","refreshToken":7}'],
    // The organization goes into a request's path, so only a login gets through.
    [
      "an organization with a path in it",
      '{"type":"hello","refreshToken":"t","organization":"a/../b"}',
    ],
    [
      "an organization longer than a login",
      `{"type":"hello","refreshToken":"t","organization":"${"a".repeat(40)}"}`,
    ],
    ["an empty organization", '{"type":"hello","refreshToken":"t","organization":""}'],
    ["null", "null"],
  ])("finds none in %s", (_name, message) => {
    expect(hello(message)).toBeUndefined();
  });

  describe("with a push part", () => {
    const push = {
      token: "ab12",
      environment: "sandbox",
      teams: ["0".repeat(64)],
      ignored: ["1".repeat(64)],
      reasons: ["review", "conflicts"],
    };
    const read = (part: object): unknown =>
      hello(JSON.stringify({ type: "hello", refreshToken: "t", push: part }))?.push;

    it("reads it, with the device token in lowercase", () => {
      expect(read({ ...push, token: "AB12" })).toEqual(push);
    });

    it("drops unknown and repeated reasons", () => {
      const reasons = ["review", "review", "deployed", "conflicts"];
      expect(read({ ...push, reasons })).toEqual(push);
      expect(read({ ...push, reasons: ["deployed"] })).toEqual({ ...push, reasons: [] });
    });

    it.each([
      ["a token that is not hex", { token: "../1" }],
      ["a token with half a byte", { token: "abc" }],
      ["an empty token", { token: "" }],
      ["a token of over 100 bytes", { token: "ab".repeat(101) }],
      ["another environment", { environment: "staging" }],
      ["a team that is not a hash", { teams: ["acme/reviewers"] }],
      ["an `ignored` entry that is not a hash", { ignored: ["acme/site"] }],
      ["no `ignored` list", { ignored: undefined }],
      ["reasons that are not text", { reasons: [7] }],
      ["no reasons", { reasons: undefined }],
    ])("ignores a push part with %s, and still accepts the hello", (_name, changes) => {
      const message = JSON.stringify({
        type: "hello",
        refreshToken: "ghr_abc",
        push: { ...push, ...changes },
      });
      expect(hello(message)).toEqual({
        refreshToken: "ghr_abc",
        organization: undefined,
        push: undefined,
        notify: [],
      });
    });
  });

  describe("with a notify part", () => {
    const read = (part: unknown): unknown =>
      hello(JSON.stringify({ type: "hello", refreshToken: "t", notify: part }))?.notify;

    it("reads the reasons, and drops unknown and repeated ones", () => {
      expect(read({ reasons: ["mention", "mention", "deployed", "review"] })).toEqual([
        "review",
        "mention",
      ]);
    });

    it.each([[{ reasons: [7] }], [{}], ["review"]])(
      "ignores the malformed part %j, and still accepts the hello",
      (part) => {
        expect(read(part)).toEqual([]);
      },
    );
  });

  it("finds none in a binary message", () => {
    expect(hello(new ArrayBuffer(8))).toBeUndefined();
  });
});

describe("expiry", () => {
  const early: Session = { id: "early", expiresAt: 100, state: "open" };
  const late: Session = { id: "late", expiresAt: 200, state: "open" };

  it("expires nothing before the first session runs out", () => {
    expect(expiry([late, early], 99)).toEqual({ expired: [], next: 100 });
  });

  it("expires a session at the second it runs out", () => {
    expect(expiry([late, early], 100)).toEqual({ expired: [early], next: 200 });
  });

  it("has no next time once every session has run out", () => {
    expect(expiry([late, early], 500)).toEqual({ expired: [late, early], next: undefined });
    expect(expiry([], 500)).toEqual({ expired: [], next: undefined });
  });
});

describe("expiredCloseCode", () => {
  it("tells an open socket to reconnect", () => {
    expect(expiredCloseCode({ id: "a", expiresAt: 1, state: "open" })).toBe(4001);
  });

  it.each(["awaitingHello", "authorizing"] as const)(
    "tells a socket still %s to sign in",
    (state) => {
      expect(expiredCloseCode({ id: "a", expiresAt: 1, state })).toBe(4003);
    },
  );
});

describe("PKCE values", () => {
  // The example in RFC 7636, appendix B.
  const verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
  const challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM";

  it("accepts the RFC's verifier and challenge", () => {
    expect(CodeVerifier.safeParse(verifier).success).toBe(true);
    expect(CodeChallenge.safeParse(challenge).success).toBe(true);
  });

  it.each(["", "short", `${challenge}=`, `${challenge}x`, "a".repeat(42) + "+"])(
    "refuses the challenge %j",
    (value) => {
      expect(CodeChallenge.safeParse(value).success).toBe(false);
    },
  );

  it.each(["", "a".repeat(42), "a".repeat(129), "a".repeat(43) + " "])(
    "refuses the verifier %j",
    (value) => {
      expect(CodeVerifier.safeParse(value).success).toBe(false);
    },
  );
});

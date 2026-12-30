import { z } from "zod";
import { parseJSON } from "./json";
import { pushReasons, type Listener, type PushReason } from "./notify";

/** How long a socket stays open before the client must reconnect and have its access checked again. */
export const sessionSeconds = 8 * 60 * 60;

/** How long a new socket may stay silent before the relay closes it. */
export const helloSeconds = 60;

/** How long the relay waits on GitHub for one socket before giving up on it. */
export const authorizingSeconds = 5 * 60;

/** The WebSocket close codes the relay sends. */
export const closeCode = {
  /** GitHub could not be reached. The client's refresh token was not used. */
  unreachable: 1011,
  /** Reconnect now: the session ran out, or someone's access changed. */
  recheck: 4001,
  /** Sign in again: GitHub refused the refresh token, replaced it before the listing failed, or got none. */
  notAuthorized: 4003,
  /** Stop: the tenant's App was uninstalled. */
  tenantGone: 4004,
} as const;

/**
 * One socket. `expiresAt` is in Unix seconds.
 *
 * A socket starts `awaitingHello`. Its first message moves it to `authorizing`, while the
 * relay asks GitHub what its user can see, and then to `open`, when it gets deliveries.
 */
export type Session = {
  id: string;
  expiresAt: number;
  state: "awaitingHello" | "authorizing" | "open";
  /** Set on an open socket whose client asked for reasons. */
  listener?: Listener;
};

/** A GitHub login. It goes into the path of a request to GitHub, so nothing else gets through. */
const Login = z.string().regex(/^[A-Za-z0-9][A-Za-z0-9\-]{0,38}$/v);

// Drops the reasons this relay doesn't recognize, so a newer app still gets the others.
const Reasons = z.array(z.string().max(100)).max(100).transform(pushReasons);
const Hashes = z.array(z.string().regex(/^[0-9a-f]{64}$/v)).max(1000);

/**
 * The notifications a phone asks for. An empty `reasons` turns them off.
 *
 * The device token goes into the path of a request to Apple, so the schema accepts only hex. It
 * allows a range of lengths because Apple says the length can change.
 */
const PushRegistration = z.object({
  token: z
    .string()
    .regex(/^(?:[0-9a-f]{2}){1,100}$/iv)
    .toLowerCase(),
  environment: z.enum(["production", "sandbox"]),
  teams: Hashes,
  ignored: Hashes,
  reasons: Reasons,
});

const HelloMessage = z.object({
  type: z.literal("hello"),
  refreshToken: z.string().min(1),
  organization: Login.optional(),
  // Ignores a malformed push or notify part, because rejecting the whole hello would sign the
  // user out.
  push: PushRegistration.optional().catch(undefined),
  notify: z.object({ reasons: Reasons }).optional().catch(undefined),
});

/**
 * The contents of a socket's first message. `organization` is the one that the client says the
 * tenant belongs to, if the client knows it. `push` describes the notifications that a phone
 * asks for. `notify` lists the reasons that a client wants on its events. It's empty when the
 * hello has no valid `notify` part.
 */
export type Hello = {
  refreshToken: string;
  organization: string | undefined;
  push: z.infer<typeof PushRegistration> | undefined;
  notify: PushReason[];
};

/**
 * Reads a socket's first message, `{"type":"hello","refreshToken":"…","organization":"acme"}`.
 *
 * The token travels in a message, not a header, because Cloudflare can show a Worker's
 * operator the headers of a request and never the contents of a socket.
 *
 * The relay does not trust `organization` and does not store it. It only names the
 * organization in one question to GitHub: see `accessForRefreshToken`.
 *
 * A phone that wants notifications adds
 * `"push":{"token":"…","environment":"production","teams":["…"],"reasons":["review"]}`.
 *
 * A Mac that posts its own notifications adds `"notify":{"reasons":["review"]}`.
 */
export function hello(message: string | ArrayBuffer): Hello | undefined {
  if (typeof message !== "string") {
    return undefined;
  }

  const parsed = HelloMessage.safeParse(parseJSON(message));
  if (!parsed.success) {
    return undefined;
  }

  const { refreshToken, organization, push, notify } = parsed.data;

  return { refreshToken, organization, push, notify: notify?.reasons ?? [] };
}

/** The sessions that have run out, and when the next one will, in Unix seconds. */
export type Expiry = { expired: Session[]; next: number | undefined };

/** Which sessions have run out at `now`, and when the next one will. */
export function expiry(sessions: Session[], now: number): Expiry {
  const expired = sessions.filter((session) => session.expiresAt <= now);
  const open = sessions.filter((session) => session.expiresAt > now);
  const next = open.length > 0 ? Math.min(...open.map((session) => session.expiresAt)) : undefined;

  return { expired, next };
}

/** The code to close a session that ran out with: an open one reconnects, the others never signed in. */
export function expiredCloseCode(session: Session): number {
  return session.state === "open" ? closeCode.recheck : closeCode.notAuthorized;
}

/** A PKCE code challenge: the base64url SHA-256 of a verifier, 43 characters. */
export const CodeChallenge = z.string().regex(/^[A-Za-z0-9_\-]{43}$/v);

/** A PKCE code verifier, as RFC 7636 defines it. */
export const CodeVerifier = z.string().regex(/^[A-Za-z0-9._~\-]{43,128}$/v);

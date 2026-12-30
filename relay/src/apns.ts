import { z } from "zod";
import type { Alert, AlertReason, Phone } from "./notify";

/** The operator's Apple push key, and the app it sends to. */
export type APNsConfig = { key: string; keyID: string; teamID: string; topic: string };

const Secrets = z.object({
  APNS_KEY: z.string().min(1),
  APNS_KEY_ID: z.string().min(1),
  APNS_TEAM_ID: z.string().min(1),
});

/** The Apple push key from the Worker's secrets, or undefined when any of them is missing. */
export function apnsConfig(env: Env): APNsConfig | undefined {
  const secrets = Secrets.safeParse(env);
  if (!secrets.success) {
    return undefined;
  }

  const { APNS_KEY: key, APNS_KEY_ID: keyID, APNS_TEAM_ID: teamID } = secrets.data;

  return { key, keyID, teamID, topic: env.APNS_TOPIC };
}

/** The signed token that proves to Apple who is sending. `issuedAt` is in Unix seconds. */
export type ProviderToken = { jwt: string; issuedAt: number };

/**
 * How long the relay reuses a token. Apple rejects a token that's more than an hour old, and a
 * sender that signs new tokens too often.
 */
const providerTokenSeconds = 50 * 60;

/**
 * Returns `last` if it's less than 50 minutes old, or signs a new token. Throws when the key is
 * malformed.
 */
export async function providerToken(
  config: APNsConfig,
  last: ProviderToken | undefined,
  now: number,
): Promise<ProviderToken> {
  if (last !== undefined && now < last.issuedAt + providerTokenSeconds) {
    return last;
  }

  const der = Uint8Array.fromBase64(config.key.replaceAll(/-----[^\-]+-----/gv, ""));
  const algorithm = { name: "ECDSA", namedCurve: "P-256", hash: "SHA-256" };
  const key = await crypto.subtle.importKey("pkcs8", der, algorithm, false, ["sign"]);

  const encoder = new TextEncoder();
  const signed = [
    { alg: "ES256", kid: config.keyID },
    { iss: config.teamID, iat: now },
  ]
    .map((part) => base64url(encoder.encode(JSON.stringify(part))))
    .join(".");
  const signature = await crypto.subtle.sign(algorithm, key, encoder.encode(signed));

  return { jwt: `${signed}.${base64url(new Uint8Array(signature))}`, issuedAt: now };
}

function base64url(bytes: Uint8Array): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

/** One request to Apple: a notification people see, or a silent push that wakes the app. */
export type Push = ({ kind: "alert" } & Alert) | { kind: "silent"; phone: Phone };

/** The title that the phone shows when it can't load the pull request. */
const titles: Record<AlertReason, string> = {
  review_requested: "Review requested",
  team_review_requested: "Team review requested",
  review: "New review",
  comment: "New comment",
  mention: "You were mentioned",
  checks_failed: "Checks failed",
};

const hosts: Record<Phone["environment"], string> = {
  production: "https://api.push.apple.com",
  sandbox: "https://api.sandbox.push.apple.com",
};

const expirationSeconds = 24 * 60 * 60;

type Message = { headers: Record<string, string>; body: unknown };

function messageFor(push: Push, now: number): Message {
  if (push.kind === "silent") {
    return {
      headers: { "apns-push-type": "background", "apns-priority": "5" },
      body: { aps: { "content-available": 1 }, hermes: { user: push.phone.user } },
    };
  }

  const { phone, repository, number, reason, detail } = push;
  const thread = `${String(repository)}/${String(number)}`;

  return {
    headers: {
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-expiration": String(now + expirationSeconds),
      "apns-collapse-id": `${thread}/${reason}`,
    },
    body: {
      aps: {
        alert: { title: titles[reason], body: "Open Hermes to see it." },
        sound: "default",
        "mutable-content": 1,
        "thread-id": thread,
      },
      hermes: { repository, number, reason, ...detail, user: phone.user },
    },
  };
}

const Refusal = z.object({ reason: z.string() });

/**
 * Sends one push to Apple. "dead" means Apple says the phone's token no longer works. When a
 * push fails for any other reason, the relay drops it. Either way it prints Apple's status and
 * reason.
 */
export async function sendPush(
  topic: string,
  jwt: string,
  push: Push,
  now: number,
): Promise<"sent" | "dead" | "dropped"> {
  const { token, environment } = push.phone;
  const { headers, body } = messageFor(push, now);

  try {
    const response = await fetch(`${hosts[environment]}/3/device/${token}`, {
      method: "POST",
      headers: { ...headers, "apns-topic": topic, authorization: `bearer ${jwt}` },
      body: JSON.stringify(body),
    });
    if (response.ok) {
      return "sent";
    }

    const refusal = Refusal.safeParse(await response.json().catch(() => undefined));
    const reason = refusal.success ? refusal.data.reason : "no reason";
    console.log(`Apple rejected a push:${String(response.status)} ${reason}`);

    const dead =
      response.status === 410 ||
      (response.status === 400 && ["BadDeviceToken", "Unregistered"].includes(reason));

    return dead ? "dead" : "dropped";
  } catch {
    // Leaves out the error, because its message can include the URL, which contains the token.
    console.log("could not reach Apple to send a push");

    return "dropped";
  }
}

import { DurableObject } from "cloudflare:workers";
import { verify } from "@octokit/webhooks-methods";
import { apnsConfig, providerToken, sendPush, type ProviderToken, type Push } from "./apns";
import { classifyDelivery } from "./delivery";
import { accessForRefreshToken, refreshTokenForCode } from "./github";
import { invites } from "./invites";
import { parseJSON } from "./json";
import { nameHash, pushPlan, type Notice, type PushPlan } from "./notify";
import { Phones } from "./phones";
import { decideRegistration, type Registration } from "./registration";
import {
  authorizingSeconds,
  closeCode,
  expiredCloseCode,
  expiry,
  helloSeconds,
  hello,
  sessionSeconds,
  type Session,
} from "./session";

/** A webhook request as GitHub sent it. */
export type Delivery = {
  /** The `X-GitHub-Event` header. */
  event: string;
  /** The `X-GitHub-Delivery` header. */
  id: string;
  /** The `X-Hub-Signature-256` header. */
  signature: string;
  /** The request body, unparsed, because the signature covers its exact bytes. */
  body: string;
};

export type RegistrationOutcome = "accepted" | "invalid" | "inviteRefused" | "alreadyRegistered";

export type DeliveryOutcome = "accepted" | "unknownTenant" | "badSignature";

export type SignIn =
  | { outcome: "signedIn"; refreshToken: string }
  | { outcome: "unknownTenant" }
  | { outcome: "refused" };

/** Whether GitHub signed this delivery with the tenant's webhook secret. */
async function signed(delivery: Delivery, secret: string): Promise<boolean> {
  // `verify` throws on an empty argument, and on a signature that is not `sha256=<hex>`.
  if (delivery.signature === "" || delivery.body === "") {
    return false;
  }

  try {
    return await verify(secret, delivery.body, delivery.signature);
  } catch {
    return false;
  }
}

/** Sends on a socket, and does nothing when it has just closed. */
function send(socket: WebSocket, message: string): void {
  try {
    socket.send(message);
  } catch {
    // The client went away between the lookup and the send. Its close handler cleans up.
  }
}

function now(): number {
  return Math.floor(Date.now() / 1000);
}

/** The session a socket carries. */
function sessionOf(socket: WebSocket): Session {
  // oxlint-disable-next-line typescript/no-unsafe-type-assertion -- the relay attaches a Session to every socket it accepts, and nothing else writes the attachment
  return socket.deserializeAttachment() as Session;
}

/** One tenant: an account whose owner registered its own GitHub App with the relay. */
export class Tenant extends DurableObject<Env> {
  /**
   * How many times every socket has been closed. A connect that was waiting on GitHub
   * compares it, to see whether its repository list went out of date meanwhile. A field is
   * enough: a waiting request keeps this object in memory.
   */
  private closures = 0;

  private readonly phones = new Phones(this.ctx.storage.sql);

  async register(body: unknown): Promise<RegistrationOutcome> {
    const decision = decideRegistration(body, await this.registration());
    switch (decision.outcome) {
      case "invalid":
      case "alreadyRegistered":
        return decision.outcome;
      case "repeated":
        return "accepted";
      case "first":
        // shortcut: a failure between using the code and storing the registration leaves the
        // owner needing another code. Keep the tenant's ID with the code if that ever happens.
        if (!(await invites(this.env).redeem(decision.registration.invite))) {
          return "inviteRefused";
        }

        await this.ctx.storage.put("registration", decision.registration);

        return "accepted";
    }
  }

  async deliver(delivery: Delivery): Promise<DeliveryOutcome> {
    const registration = await this.registration();
    if (registration === undefined) {
      return "unknownTenant";
    }

    if (!(await signed(delivery, registration.webhookSecret))) {
      return "badSignature";
    }

    const action = classifyDelivery(delivery.event, delivery.body);
    if (action.action === "delete") {
      this.closeEverySocket(closeCode.tenantGone, "uninstalled");
      await this.ctx.storage.deleteAll();

      return "accepted";
    }

    const phones = this.phones.current(now());
    const listening = this.ctx
      .getWebSockets()
      .map(sessionOf)
      .flatMap(({ id, listener }) => (listener === undefined ? [] : [{ id, listener }]));
    // `pushPlan` parses the delivery's body, so the relay calls it only when a phone or a
    // connected client asked for notifications.
    const plan =
      phones.length + listening.length === 0
        ? undefined
        : await pushPlan(
            delivery.event,
            parseJSON(delivery.body),
            phones,
            listening.map(({ listener }) => listener),
          );
    const notices = new Map(
      plan?.action === "send" ? listening.map(({ id }, index) => [id, plan.notices[index]]) : [],
    );

    switch (action.action) {
      case "forward":
        this.forward(delivery, action.repository, notices);
        break;
      case "recheck":
        // A WebSocket sends messages in order, so each client gets the event before its close frame.
        if (action.repository !== undefined) {
          this.forward(delivery, action.repository, notices);
        }

        this.closeEverySocket(closeCode.recheck, "recheck");
        break;
      case "ignore":
        break;
    }

    if (plan !== undefined) {
      await this.notifyPhones(plan);
    }

    return "accepted";
  }

  /** Sends the pushes a delivery calls for, or deletes the phones of a user who was removed. */
  private async notifyPhones(plan: PushPlan): Promise<void> {
    switch (plan.action) {
      case "forget":
        this.phones.deleteUser(plan.user);
        break;
      case "send": {
        const woken = plan.silent ? this.phones.takeSilent(now()) : [];
        if (plan.silent) {
          // Sets the alarm for the silent pushes that were held back.
          await this.closeExpiredSessions();
        }

        await this.send([
          ...plan.alerts.map((alert): Push => ({ kind: "alert", ...alert })),
          ...woken.map((phone): Push => ({ kind: "silent", phone })),
        ]);
        break;
      }
    }
  }

  /**
   * Sends pushes to Apple, and deletes each phone whose token Apple reports as invalid.
   *
   * shortcut: a Worker on the free plan may make 50 requests per invocation, so the relay
   * drops any pushes past that number. Use a paid plan, or a queue, for a tenant with that
   * many phones.
   */
  private async send(pushes: Push[]): Promise<void> {
    const config = apnsConfig(this.env);
    if (config === undefined || pushes.length === 0) {
      return;
    }

    // The token is in storage because this object can leave memory between deliveries, and
    // signing a new token each time could exceed Apple's limit.
    // shortcut: each tenant signs its own token. Share one token if Apple responds with
    // TooManyProviderTokenUpdates.
    const last = await this.ctx.storage.get<ProviderToken>("providerToken");
    const token = await providerToken(config, last, now()).catch(() => undefined);
    if (token === undefined) {
      console.log("APNS_KEY is not a .p8 key");

      return;
    }

    if (token !== last) {
      await this.ctx.storage.put("providerToken", token);
    }

    await Promise.all(
      pushes.map(async (push) => {
        const outcome = await sendPush(config.topic, token.jwt, push, now());
        if (outcome === "dead") {
          this.phones.delete(push.phone.token);
        }
      }),
    );
  }

  /**
   * Sends a delivery to the sockets whose user can see its repository. `notices` maps a
   * session's ID to the notice to add to that session's message.
   */
  private forward(
    delivery: Delivery,
    repository: number,
    notices: Map<string, Notice | undefined>,
  ): void {
    if (!this.hasSessionTable) {
      return;
    }

    const sessions = new Set(
      this.ctx.storage.sql
        .exec<{ session: string }>(
          "SELECT session FROM session_repository WHERE repository = ?",
          repository,
        )
        .toArray()
        .map((row) => row.session),
    );
    if (sessions.size === 0) {
      return;
    }

    // The body goes in as GitHub sent it, so the client gets the payload byte for byte.
    const start =
      `{"type":"event","event":${JSON.stringify(delivery.event)},` +
      `"delivery":${JSON.stringify(delivery.id)},`;
    const end = `"payload":${delivery.body}}`;

    for (const socket of this.ctx.getWebSockets()) {
      const session = sessionOf(socket);
      if (!sessions.has(session.id)) {
        continue;
      }

      const notice = notices.get(session.id);
      if (notice === undefined) {
        send(socket, start + end);
      } else {
        const { detail, ...rest } = notice;
        send(socket, `${start}"notify":${JSON.stringify({ ...rest, ...detail })},${end}`);
      }
    }
  }

  /**
   * Closes the sockets a delivery affects. A socket waiting on GitHub is left alone: its
   * refresh token is spent, so it must get its session message, and `closures` tells it
   * what happened meanwhile. A socket that has not said hello has no repository list to go
   * out of date, so only the end of the tenant closes it.
   */
  private closeEverySocket(code: number, reason: string): void {
    this.closures += 1;
    for (const socket of this.ctx.getWebSockets()) {
      const { state } = sessionOf(socket);
      if (state === "authorizing") {
        continue;
      }

      if (state === "awaitingHello" && code === closeCode.recheck) {
        continue;
      }

      this.end(socket, code, reason);
    }
  }

  /** Forgets a socket's session and closes it. */
  private end(socket: WebSocket, code: number, reason: string): void {
    this.forget(socket);
    try {
      socket.close(code, reason);
    } catch {
      // The client closed first.
    }
  }

  /** The tenant App's client ID, which GitHub's sign-in page needs. */
  async clientID(): Promise<string | undefined> {
    return (await this.registration())?.clientID;
  }

  /** Finishes a browser sign-in: trades GitHub's code for the user's refresh token. */
  async signIn(code: string, verifier: string, redirectURL: string): Promise<SignIn> {
    const registration = await this.registration();
    if (registration === undefined) {
      return { outcome: "unknownTenant" };
    }

    const refreshToken = await refreshTokenForCode(registration, code, verifier, redirectURL);

    return refreshToken === undefined || refreshToken === ""
      ? { outcome: "refused" }
      : { outcome: "signedIn", refreshToken };
  }

  /**
   * Opens a socket. The client says who it is in its first message, not in this request,
   * so its refresh token is never in a header.
   */
  override async fetch(_request: Request): Promise<Response> {
    if ((await this.registration()) === undefined) {
      return new Response(null, { status: 404 });
    }

    const session: Session = {
      id: crypto.randomUUID(),
      expiresAt: now() + helloSeconds,
      state: "awaitingHello",
    };
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server);
    server.serializeAttachment(session);
    await this.closeExpiredSessions();

    return new Response(null, { status: 101, webSocket: client });
  }

  /**
   * Takes a socket's first message, which carries the user's refresh token.
   *
   * The relay uses the token, keeps the IDs of the repositories the user can see for as long
   * as the socket is open, and sends the replacement token back as the session message.
   */
  override async webSocketMessage(socket: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const session = sessionOf(socket);
    // A client sends one message. Anything after it is ignored.
    if (session.state !== "awaitingHello") {
      return;
    }

    const greeting = hello(message);
    if (greeting === undefined) {
      this.end(socket, closeCode.notAuthorized, "no hello");

      return;
    }

    const registration = await this.registration();
    if (registration === undefined) {
      this.end(socket, closeCode.tenantGone, "uninstalled");

      return;
    }

    socket.serializeAttachment({
      ...session,
      state: "authorizing",
      expiresAt: now() + authorizingSeconds,
    } satisfies Session);
    const { closures } = this;

    const canPush = apnsConfig(this.env) !== undefined;
    const push = canPush ? greeting.push : undefined;
    const access = await accessForRefreshToken(
      registration,
      greeting.refreshToken,
      greeting.organization,
      (push !== undefined && push.reasons.length > 0) || greeting.notify.length > 0,
    ).catch(() => "unreachable" as const);
    if (access === "unreachable") {
      this.end(socket, closeCode.unreachable, "GitHub unreachable");

      return;
    }

    if (access === "refused") {
      this.end(socket, closeCode.notAuthorized, "token refused");

      return;
    }

    // GitHub already replaced the old token, so the client can't retry with it.
    if (access === "spent") {
      this.end(socket, closeCode.notAuthorized, "listing failed");

      return;
    }

    // The new refresh token is not sent: someone GitHub says is outside the organization has
    // no use for a session, and Hermes stops reconnecting when its token is spent.
    if (!access.affiliated) {
      this.end(socket, closeCode.notAuthorized, "not a member");

      return;
    }

    const identity =
      access.user === undefined
        ? undefined
        : {
            user: await nameHash("user", String(access.user.id)),
            login: await nameHash("login", access.user.login),
          };

    // Deliveries ran while GitHub answered. One may have deleted the tenant, or closed every
    // open socket because someone's access changed, which makes the list just read out of date.
    if ((await this.registration()) === undefined) {
      this.end(socket, closeCode.tenantGone, "uninstalled");

      return;
    }

    const outOfDate = closures !== this.closures;

    const listener =
      identity === undefined || greeting.notify.length === 0
        ? undefined
        : { ...identity, reasons: greeting.notify };
    const open: Session = {
      id: session.id,
      expiresAt: now() + sessionSeconds,
      state: "open",
      ...(listener === undefined ? {} : { listener }),
    };
    socket.serializeAttachment(open);
    if (!outOfDate) {
      this.createSessionTable();
      for (const repository of access.repositories) {
        this.ctx.storage.sql.exec(
          "INSERT OR IGNORE INTO session_repository (repository, session) VALUES (?, ?)",
          repository.id,
          open.id,
        );
      }

      if (push?.reasons.length === 0) {
        this.phones.delete(push.token);
      } else if (push !== undefined && identity !== undefined) {
        this.phones.save({ ...push, ...identity }, now());
      }
    }

    await this.closeExpiredSessions();

    send(
      socket,
      JSON.stringify({
        type: "session",
        refreshToken: access.refreshToken,
        expiresAt: open.expiresAt,
        repositories: access.repositories.map((repository) => repository.fullName),
        push: canPush,
        // False only when the client asked for reasons and `GET /user` failed. A client whose
        // hello had no `notify` part reads `true` here to learn that the relay supports the part.
        notify: listener !== undefined || greeting.notify.length === 0,
      }),
    );
    // The old refresh token is spent, so the client needs the session message either way.
    // With an out-of-date list it then reconnects for a fresh one.
    if (outOfDate) {
      this.end(socket, closeCode.recheck, "recheck");
    }
  }

  override async alarm(): Promise<void> {
    const owed = this.phones.takeOwed(now());
    await this.closeExpiredSessions();
    await this.send(owed.map((phone) => ({ kind: "silent", phone })));
  }

  override webSocketClose(socket: WebSocket): void {
    this.forget(socket);
  }

  override webSocketError(socket: WebSocket): void {
    this.forget(socket);
  }

  /**
   * Closes the sockets whose session ran out. Then sets the object's one alarm for the
   * earliest of these times:
   * - when the next session runs out
   * - when a held-back silent push is due
   * - when a phone's row expires
   */
  private async closeExpiredSessions(): Promise<void> {
    const sockets = this.ctx.getWebSockets();
    const sessions = sockets.map((socket) => sessionOf(socket));
    const { expired, next } = expiry(sessions, now());

    for (const socket of sockets) {
      const session = sessionOf(socket);
      if (expired.some((other) => other.id === session.id)) {
        this.end(socket, expiredCloseCode(session), "expired");
      }
    }

    this.forgetSessionsWithoutSocket(sessions.filter((session) => !expired.includes(session)));
    const times = [next, this.phones.nextDue(now())].filter((time) => time !== undefined);
    if (times.length > 0) {
      await this.ctx.storage.setAlarm(Math.min(...times) * 1000);
    }
  }

  /**
   * Deletes the repository IDs of sessions that have no open socket. A socket that ends when
   * the Durable Object shuts down may never report its close.
   */
  private forgetSessionsWithoutSocket(open: Session[]): void {
    if (!this.hasSessionTable) {
      return;
    }

    const stored = this.ctx.storage.sql
      .exec<{ session: string }>("SELECT DISTINCT session FROM session_repository")
      .toArray();
    for (const { session } of stored) {
      if (!open.some((other) => other.id === session)) {
        this.ctx.storage.sql.exec("DELETE FROM session_repository WHERE session = ?", session);
      }
    }
  }

  /** Deletes the repository IDs kept for a socket's session. */
  private forget(socket: WebSocket): void {
    if (!this.hasSessionTable) {
      return;
    }

    const session = sessionOf(socket);
    this.ctx.storage.sql.exec("DELETE FROM session_repository WHERE session = ?", session.id);
  }

  /**
   * Creates the table of which session can see which repository. Only a connect creates it,
   * so a deleted tenant, whose sockets report their close afterwards, keeps nothing stored.
   */
  private createSessionTable(): void {
    this.ctx.storage.sql.exec(
      `CREATE TABLE IF NOT EXISTS session_repository (
        repository INTEGER NOT NULL,
        session TEXT NOT NULL,
        PRIMARY KEY (repository, session)
      ) WITHOUT ROWID`,
    );
  }

  private get hasSessionTable(): boolean {
    const tables = this.ctx.storage.sql.exec(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'session_repository'",
    );

    return tables.toArray().length > 0;
  }

  private async registration(): Promise<Registration | undefined> {
    return await this.ctx.storage.get<Registration>("registration");
  }
}

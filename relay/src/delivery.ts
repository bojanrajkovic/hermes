import { z } from "zod";
import { parseJSON } from "./json";

// The only fields of a GitHub payload the relay reads.
const Routing = z.object({
  action: z.string().optional(),
  repository: z.object({ id: z.number() }).nullish(),
});

export type DeliveryAction =
  /** Send the delivery to the sessions that can see this repository. */
  | { action: "forward"; repository: number }
  /**
   * Someone's access may have changed: close every socket so each client is checked again.
   * For a `repository` event, the tenant first forwards the delivery to the sockets whose user
   * can see `repository`, so Hermes reloads the account's repository list.
   */
  | { action: "recheck"; repository?: number }
  /** The App was uninstalled: delete the tenant. */
  | { action: "delete" }
  | { action: "ignore" };

/** Events that change who can see which repositories. */
const accessEvents = new Set([
  "installation_repositories",
  "member",
  "membership",
  "organization",
  "repository",
  "team",
  "team_add",
]);

/** Decides what the relay does with a delivery whose signature has been verified. */
export function classifyDelivery(event: string, body: string): DeliveryAction {
  const parsed = Routing.safeParse(parseJSON(body));
  if (!parsed.success) {
    return { action: "ignore" };
  }

  const payload = parsed.data;

  if (event === "installation") {
    return payload.action === "deleted" ? { action: "delete" } : { action: "ignore" };
  }

  const repository = payload.repository?.id;

  if (event === "repository" && repository !== undefined) {
    return { action: "recheck", repository };
  }

  if (accessEvents.has(event)) {
    return { action: "recheck" };
  }

  if (repository !== undefined) {
    return { action: "forward", repository };
  }

  return { action: "ignore" };
}

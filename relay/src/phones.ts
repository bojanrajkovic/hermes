import { z } from "zod";
import { parseJSON } from "./json";
import { pushReasons, silentPush, silentPushSeconds, type Phone } from "./notify";

const daySeconds = 24 * 60 * 60;

/** How long the relay keeps a phone after its last hello. */
const keptDays = 30;

/** A phone as its row stores it: lists are JSON text, and SQLite has no booleans. */
type Row = Omit<Phone, "teams" | "ignored" | "reasons" | "silentPushOwed"> & {
  teams: string;
  ignored: string;
  reasons: string;
  silentPushOwed: number;
};

const Strings = z.array(z.string());

/**
 * Stores one tenant's phones that asked for notifications. Each phone has one row, keyed by
 * device token.
 */
export class Phones {
  private readonly sql: SqlStorage;

  constructor(sql: SqlStorage) {
    this.sql = sql;
  }

  /**
   * Adds a phone or replaces what it asked for, and keeps it for 30 days from `now`. Leaves the
   * time of its last silent push, so a phone that reconnects still waits for the next one.
   */
  save(phone: Omit<Phone, "expiresOn" | "silentPushAt" | "silentPushOwed">, now: number): void {
    // Created here, on a hello, so a deleted tenant's storage stays empty.
    this.sql.exec(
      `CREATE TABLE IF NOT EXISTS phone (
        token TEXT PRIMARY KEY,
        environment TEXT NOT NULL,
        user TEXT NOT NULL,
        login TEXT NOT NULL,
        teams TEXT NOT NULL,
        ignored TEXT NOT NULL,
        reasons TEXT NOT NULL,
        expires_on INTEGER NOT NULL,
        silent_push_at INTEGER NOT NULL DEFAULT 0,
        silent_push_owed INTEGER NOT NULL DEFAULT 0
      ) WITHOUT ROWID`,
    );
    this.sql.exec(
      `INSERT INTO phone (token, environment, user, login, teams, ignored, reasons, expires_on)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (token) DO UPDATE SET
        environment = excluded.environment,
        user = excluded.user,
        login = excluded.login,
        teams = excluded.teams,
        ignored = excluded.ignored,
        reasons = excluded.reasons,
        expires_on = excluded.expires_on`,
      phone.token,
      phone.environment,
      phone.user,
      phone.login,
      JSON.stringify(phone.teams),
      JSON.stringify(phone.ignored),
      JSON.stringify(phone.reasons),
      Math.floor(now / daySeconds) + keptDays,
    );
  }

  delete(token: string): void {
    if (this.hasTable) {
      this.sql.exec("DELETE FROM phone WHERE token = ?", token);
    }
  }

  /** Deletes the phones of the user with this hash. */
  deleteUser(user: string): void {
    if (this.hasTable) {
      this.sql.exec("DELETE FROM phone WHERE user = ?", user);
    }
  }

  /** Deletes the phones past their last day, and returns the rest. */
  current(now: number): Phone[] {
    if (!this.hasTable) {
      return [];
    }

    this.sql.exec("DELETE FROM phone WHERE expires_on < ?", Math.floor(now / daySeconds));

    return this.sql
      .exec<Row>(
        `SELECT token, environment, user, login, teams, ignored, reasons,
          expires_on AS expiresOn, silent_push_at AS silentPushAt,
          silent_push_owed AS silentPushOwed
        FROM phone`,
      )
      .toArray()
      .map((row) => ({
        ...row,
        teams: Strings.parse(parseJSON(row.teams)),
        ignored: Strings.parse(parseJSON(row.ignored)),
        reasons: pushReasons(Strings.parse(parseJSON(row.reasons))),
        silentPushOwed: row.silentPushOwed === 1,
      }));
  }

  /**
   * The phones to wake now because a pull request's state may have changed. Marks each phone
   * that was woken too recently, so that `takeOwed` returns it when its wait ends.
   */
  takeSilent(now: number): Phone[] {
    return this.current(now).filter((phone) => {
      const when = silentPush(phone, now);
      if (when === "later" && !phone.silentPushOwed) {
        this.sql.exec("UPDATE phone SET silent_push_owed = 1 WHERE token = ?", phone.token);
      }

      if (when === "now") {
        this.markWoken(phone, now);
      }

      return when === "now";
    });
  }

  /** The phones whose held-back silent push is now due. */
  takeOwed(now: number): Phone[] {
    return this.current(now).filter((phone) => {
      const when = silentPush(phone, now);
      if (!phone.silentPushOwed || when === "later") {
        return false;
      }

      // This also clears the mark of a phone that has since turned the state reasons off.
      this.markWoken(phone, now);

      return when === "now";
    });
  }

  private markWoken(phone: Phone, now: number): void {
    this.sql.exec(
      "UPDATE phone SET silent_push_at = ?, silent_push_owed = 0 WHERE token = ?",
      now,
      phone.token,
    );
  }

  /** The earliest time, in Unix seconds, when a held-back silent push is due or a row expires. */
  nextDue(now: number): number | undefined {
    const times = this.current(now).flatMap((phone) => [
      (phone.expiresOn + 1) * daySeconds,
      ...(phone.silentPushOwed ? [phone.silentPushAt + silentPushSeconds] : []),
    ]);

    return times.length > 0 ? Math.min(...times) : undefined;
  }

  private get hasTable(): boolean {
    return (
      this.sql.exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'phone'").toArray()
        .length > 0
    );
  }
}

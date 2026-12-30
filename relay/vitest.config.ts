import { generateKeyPairSync } from "node:crypto";
import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { configDefaults, defineConfig } from "vitest/config";

// The tests' value for the OPERATOR_TOKEN secret, which wrangler reads from the environment.
process.env.OPERATOR_TOKEN = "operator-token";

// A push key generated for this test run, in the same format as Apple's .p8 file.
const APNS_KEY = generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({
  type: "pkcs8",
  format: "pem",
});

// The lint fixture test starts Oxlint, which needs Node.
const NODE = ["tests/lint/**/*.test.ts"];

export default defineConfig({
  test: {
    // Files and the tests in them run in a random order, so a test that relies on another having
    // run first fails. A failing run prints its seed; `--sequence.seed=<seed>` replays that order.
    sequence: { shuffle: true },
    projects: [
      // Runs inside the Workers runtime, with the bindings wrangler.jsonc declares.
      {
        extends: true,
        plugins: [
          cloudflareTest({
            wrangler: { configPath: "./wrangler.jsonc" },
            miniflare: {
              bindings: { APNS_KEY, APNS_KEY_ID: "KEY1234567", APNS_TEAM_ID: "TEAM123456" },
            },
          }),
        ],
        test: {
          name: "worker",
          include: ["tests/**/*.test.ts"],
          exclude: [...configDefaults.exclude, ...NODE],
        },
      },
      { extends: true, test: { name: "node", include: NODE } },
    ],
  },
});

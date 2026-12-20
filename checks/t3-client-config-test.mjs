// Execute the compiled Connect config getter directly from the shipped ES module
// without depending on hashed filenames or minified export names. A minimal
// document stub satisfies Vite's preload helper and module-init listeners in
// Node without full DOM boot.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const directory = process.argv[2];
const EXPECTED_CLERK_PUBLISHABLE_KEY = "pk_live_Y2xlcmsudDMuY29kZXMk";
const EXPECTED_CLERK_JWT_TEMPLATE = "t3-relay";
const EXPECTED_RELAY_URL = "https://relay.t3.codes";
const REQUIRED_KEYS = ["clerkPublishableKey", "clerkJwtTemplate", "relayUrl"];

globalThis.document = {
  createElement: () => ({ relList: { supports: () => true } }),
  addEventListener: () => {},
  removeEventListener: () => {},
};

const candidates = fs
  .readdirSync(directory)
  .filter((name) => name.endsWith(".js"))
  .filter((name) => {
    const src = fs.readFileSync(path.join(directory, name), "utf8");
    return REQUIRED_KEYS.every((key) => src.includes(key));
  });

assert.ok(candidates.length >= 1, "expected a compiled asset containing Connect config keys");

const configs = [];
for (const name of candidates) {
  const mod = await import(pathToFileURL(path.join(directory, name)).href);
  for (const [exportName, value] of Object.entries(mod)) {
    if (typeof value !== "function" || value.length !== 0) continue;
    // Only invoke exports whose body references the Connect config keys; Vite
    // can bundle unrelated exports (such as async client-settings hydration)
    // into the same chunk, and calling them can trigger unhandled rejections.
    const fnSrc = Function.prototype.toString.call(value);
    if (!REQUIRED_KEYS.every((key) => fnSrc.includes(key))) continue;
    let result;
    try {
      result = value();
    } catch {
      continue;
    }
    if (
      result &&
      typeof result === "object" &&
      !Array.isArray(result) &&
      REQUIRED_KEYS.every((key) => Object.hasOwn(result, key))
    ) {
      configs.push({ name, exportName, config: result });
    }
  }
}

assert.equal(
  configs.length,
  1,
  `expected exactly one compiled Connect config getter, found ${configs.length}`,
);

const { config } = configs[0];
assert.equal(config.clerkPublishableKey, EXPECTED_CLERK_PUBLISHABLE_KEY);
assert.equal(config.clerkJwtTemplate, EXPECTED_CLERK_JWT_TEMPLATE);
assert.equal(typeof config.relayUrl, "string");
assert.equal(new URL(config.relayUrl).origin, EXPECTED_RELAY_URL);
console.log("compiled Connect configuration verified");

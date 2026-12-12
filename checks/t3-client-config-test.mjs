// Importing the compiled getter loads a preload helper that requires document.
// Inspect the shipped JS object literal without depending on chunk names or minified exports.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const directory = process.argv[2];
const EXPECTED_CLERK_PUBLISHABLE_KEY = "pk_live_Y2xlcmsudDMuY29kZXMk";
const EXPECTED_CLERK_JWT_TEMPLATE = "t3-relay";
const EXPECTED_RELAY_URL = "https://relay.t3.codes";

const setting = /\b(clerkPublishableKey|clerkJwtTemplate|relayUrl)\s*:\s*(?:[\w$]+\(\s*)?([`"'])([^`"']*)\2\s*\)?\s*(?:[,}]|$)/g;

function extractConnectConfigs(bundle) {
  const configs = [];
  let cursor = 0;
  while ((cursor = bundle.indexOf("clerkPublishableKey", cursor)) !== -1) {
    // Walk backward to the enclosing '{' of this object literal, then scan forward
    // to its balanced '}' so unrelated objects in the same bundle cannot combine.
    let start = bundle.lastIndexOf("{", cursor);
    if (start === -1) {
      cursor += 1;
      continue;
    }
    let depth = 0;
    let end = -1;
    let quote = null;
    for (let i = start; i < bundle.length; i += 1) {
      const ch = bundle[i];
      if (quote) {
        if (ch === "\\") {
          i += 1;
        } else if (ch === quote) {
          quote = null;
        }
        continue;
      }
      if (ch === "'" || ch === '"' || ch === "`") {
        quote = ch;
      } else if (ch === "{") {
        depth += 1;
      } else if (ch === "}") {
        depth -= 1;
        if (depth === 0) {
          end = i + 1;
          break;
        }
      }
    }
    if (end === -1) {
      cursor += 1;
      continue;
    }
    const objText = bundle.slice(start, end);
    const config = {};
    for (const [, key, , value] of objText.matchAll(setting)) {
      config[key] = value.trim();
    }
    if (config.clerkPublishableKey && config.clerkJwtTemplate && config.relayUrl) {
      configs.push(config);
    }
    cursor = end;
  }
  return configs;
}

function validateConfig(config) {
  assert.equal(config.clerkPublishableKey, EXPECTED_CLERK_PUBLISHABLE_KEY);
  assert.equal(config.clerkJwtTemplate, EXPECTED_CLERK_JWT_TEMPLATE);
  assert.equal(new URL(config.relayUrl).origin, EXPECTED_RELAY_URL);
}

// Self-check that split objects, truncated keys, and wrong relays are rejected.
assert.deepEqual(
  extractConnectConfigs(
    'var a={clerkPublishableKey:"pk_live_Y2xlcmsudDMuY29kZXMk"},b={clerkJwtTemplate:"t3-relay"},c={relayUrl:"https://relay.t3.codes"};'
  ),
  [],
  "split objects must not combine into a Connect config",
);
assert.throws(() => validateConfig({
  clerkPublishableKey: "pk_live_",
  clerkJwtTemplate: EXPECTED_CLERK_JWT_TEMPLATE,
  relayUrl: EXPECTED_RELAY_URL,
}));
assert.throws(() => validateConfig({
  clerkPublishableKey: EXPECTED_CLERK_PUBLISHABLE_KEY,
  clerkJwtTemplate: EXPECTED_CLERK_JWT_TEMPLATE,
  relayUrl: "https://wrong.example.com",
}));

const configs = [];
for (const name of fs.readdirSync(directory)) {
  if (!name.endsWith(".js")) continue;
  const bundle = fs.readFileSync(path.join(directory, name), "utf8");
  configs.push(...extractConnectConfigs(bundle));
}
assert.ok(configs.length >= 1, "expected at least one compiled Connect configuration object");
for (const config of configs) {
  validateConfig(config);
}
console.log("compiled Connect configuration verified");

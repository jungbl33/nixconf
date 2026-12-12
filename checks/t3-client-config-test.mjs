// Importing the compiled getter loads a preload helper that requires document.
// Inspect the shipped JS without depending on chunk names or minified exports.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const directory = process.argv[2];
// A setting can be a string literal or a literal passed to a normalizer.
const setting = /\b(clerkPublishableKey|clerkJwtTemplate|relayUrl)\s*:\s*(?:[\w$]+\(\s*)?([`"'])([^`"']*)\2\s*\)?\s*[,}]/g;
const configs = [];
for (const name of fs.readdirSync(directory)) {
  if (!name.endsWith(".js")) continue;
  const bundle = fs.readFileSync(path.join(directory, name), "utf8");
  const config = {};
  for (const [, key, , value] of bundle.matchAll(setting)) {
    config[key] = value.trim();
  }
  if (config.clerkPublishableKey && config.clerkJwtTemplate && config.relayUrl) configs.push(config);
}
assert.equal(configs.length, 1, "expected one compiled Connect configuration with non-empty Clerk and relay settings");
const [config] = configs;
assert.ok(config.clerkPublishableKey.startsWith("pk_live_"));
assert.equal(new URL(config.relayUrl).protocol, "https:");
console.log("compiled Connect configuration verified");

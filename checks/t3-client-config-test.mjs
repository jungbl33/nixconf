// Inspect the delivered client, not the recipe that was meant to configure it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const directory = process.argv[2];
const keys = ["clerkPublishableKey", "clerkJwtTemplate", "relayUrl"];
const extract = (bundle, key) => {
  const match = bundle.match(
    new RegExp(key + ":\\s*(?:[\\w$]+\\(\\s*)?([`\"'])([^`\"']+)\\1\\s*\\)?"),
  );
  return match ? match[2].trim() : "";
};
const configs = [];
for (const name of fs.readdirSync(directory).filter((entry) => entry.endsWith(".js")).sort()) {
  const bundle = fs.readFileSync(path.join(directory, name), "utf8");
  if (!keys.every((key) => bundle.includes(key))) continue;
  const config = Object.fromEntries(keys.map((key) => [key, extract(bundle, key)]));
  if (keys.every((key) => config[key])) configs.push(config);
}
assert.equal(configs.length, 1, "expected one compiled Connect configuration with non-empty Clerk and relay settings");
const [config] = configs;
assert.ok(config.clerkPublishableKey.startsWith("pk_live_"));
assert.equal(new URL(config.relayUrl).protocol, "https:");
console.log("compiled Connect configuration verified");

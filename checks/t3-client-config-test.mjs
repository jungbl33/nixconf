// Inspect the delivered client, not the recipe that was meant to configure it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const directory = process.argv[2];
const files = fs.readdirSync(directory).filter((name) => /^publicConfig-.*\.js$/.test(name));
assert.equal(files.length, 1, "expected one compiled Connect configuration module");
const file = path.join(directory, files[0]);
const bundle = fs.readFileSync(file, "utf8");
const config = {};
for (const key of ["clerkPublishableKey", "clerkJwtTemplate", "relayUrl"]) {
  const match = bundle.match(new RegExp(key + ":\\s*[\\w$]+\\(\\s*([`\"'])(.*?)\\1\\s*\\)"));
  assert.ok(match, `cannot inspect compiled ${key}; review the changed client format`);
  assert.ok(match[2].trim(), `compiled ${key} is empty; Connect login would be hidden`);
  config[key] = match[2];
}
assert.ok(config.clerkPublishableKey.startsWith("pk_live_"));
assert.equal(new URL(config.relayUrl).protocol, "https:");
console.log("compiled Connect configuration verified");

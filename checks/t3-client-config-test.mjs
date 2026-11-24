// Inspect the delivered client, not the recipe that was meant to configure it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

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

// Run upstream's real gate against the values embedded in that same artifact.
const map = JSON.parse(fs.readFileSync(file + ".map", "utf8"));
const index = map.sources.findIndex((source) => source.endsWith("/cloud/publicConfig.ts"));
assert.ok(index >= 0, "missing original configuration source");
const gate = map.sourcesContent[index].match(
  /^export function hasCloudPublicConfig\(\): boolean \{[\s\S]*?^\}/m,
);
assert.ok(gate, "review upstream's changed Connect gate");
function check(window, values = config) {
  const context = vm.createContext({
    window,
    resolveCloudPublicConfig: () => values,
    clerkFrontendApiHostnameFromPublishableKey: (key) =>
      Buffer.from(key.split("_").slice(2).join("_"), "base64").toString().replace(/\$$/, ""),
  });
  return vm.runInContext(
    gate[0].replace("export ", "").replace("(): boolean", "()") + "\nhasCloudPublicConfig()",
    context,
  );
}
const location = { hostname: "app.t3.codes", protocol: "https:", port: "" };
assert.equal(check({ desktopBridge: {}, location }), true, "desktop login must be exposed");
assert.equal(check({ location }), true, "hosted web login must be exposed");
assert.equal(check({ desktopBridge: {}, location }, { ...config, clerkJwtTemplate: "" }), false);
assert.equal(check({ location: { ...location, hostname: "orion.example.ts.net" } }), false);
assert.equal(check({ location: { ...location, protocol: "http:" } }), false);
console.log("compiled Connect configuration and upstream origin gate verified");

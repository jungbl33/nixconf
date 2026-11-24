// Exercise upstream context selection without importing or starting the backend.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const cliPath = process.argv[2];
const createMarker = "\tconst setUpTab = async (snapshot, opened, crashedUrl) => {";
let backend = readFileSync(cliPath, "utf8");
if (!backend.includes(createMarker)) {
  const imports = [...backend.matchAll(/import\("(\.\/server-[^"/]+\.mjs)"\)/g)];
  assert.equal(imports.length, 1, "CLI must reference exactly one server chunk");
  backend = readFileSync(new URL(imports[0][1], pathToFileURL(cliPath)), "utf8");
}

assert.equal(backend.split(createMarker).length - 1, 1, "upstream setUpTab must exist exactly once");
const create = backend.indexOf(createMarker);
const start = backend.indexOf("\t\tconst desktop =", create);
const end = backend.indexOf("\n\t\tconst page =", start);
assert.ok(start > create && end > start, "context creation boundaries must exist");
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const contextForTab = new AsyncFunction(
  "snapshot",
  "{ adopted, desktopRenders, connectDesktop, contexts, tabKey, prepareContext, opened, runPromise, manager, ThreadId, ignore }",
  backend.slice(start, end) + "\nreturn context;",
);

async function attempt(profileId, attached, { adopted = false, connectError = false, automationOwner } = {}) {
  const native = { kind: "native" };
  const headless = { kind: "headless" };
  const page = { context: () => native, isClosed: () => false, emulateMedia: async () => {} };
  const fallbackArguments = [];
  let context;
  let error;
  try {
    context = await contextForTab(
      { profileId, threadId: "fixture-thread", tabId: "fixture-tab", automationOwner },
      {
        adopted: adopted ? { page } : undefined,
        desktopRenders: async () => attached,
        connectDesktop: async () => {
          if (connectError) throw new Error("fixture native attach failure");
          return { page, close: async () => {} };
        },
        contexts: { contextFor: async (...args) => {
          fallbackArguments.push(args);
          return headless;
        } },
        tabKey: () => "fixture-tab",
        prepareContext: async () => {},
        opened: [],
        runPromise: async () => {},
        manager: { markHeadless: () => ({ pipe: () => {} }) },
        ThreadId: { make: (id) => id },
        ignore: () => {},
      },
    );
  } catch (cause) {
    error = cause;
  }
  return { context, error, fallbackArguments };
}

let result = await attempt("default", false);
assert.equal(result.error, undefined);
assert.equal(result.context?.kind, "headless", "missing native host retains upstream fallback");
assert.deepEqual(result.fallbackArguments, [["default", undefined]]);

result = await attempt("default", true);
assert.equal(result.error, undefined);
assert.equal(result.context?.kind, "native");
assert.deepEqual(result.fallbackArguments, []);

result = await attempt("default", false, { adopted: true });
assert.equal(result.error, undefined);
assert.equal(result.context?.kind, "native", "adopted native popups remain usable");
assert.deepEqual(result.fallbackArguments, []);

result = await attempt("default", true, { connectError: true });
assert.match(result.error?.message ?? "", /fixture native attach failure/);
assert.deepEqual(result.fallbackArguments, [], "connection failure must propagate");

for (const [profileId, automationOwner, expectedContextKey] of [
  [undefined, undefined, undefined],
  ["incognito", undefined, "fixture-tab"],
  [undefined, "fixture-agent", "fixture-tab"],
  ["default", "fixture-agent", undefined],
]) {
  result = await attempt(profileId, false, { automationOwner });
  assert.equal(result.error, undefined);
  assert.equal(result.context?.kind, "headless");
  assert.deepEqual(result.fallbackArguments, [[profileId ?? "default", expectedContextKey]]);
}
console.log("PASS: 8 native context cases for persistent and isolated profiles");

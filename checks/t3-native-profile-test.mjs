// Exercise cached upstream context selection used by the Default profile.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const backend = readFileSync(process.argv[2], "utf8");
const create = backend.indexOf("\tconst setUpTab = async (snapshot, opened) => {");
assert.ok(create >= 0, "upstream setUpTab must exist");
const start = backend.indexOf("\t\tconst desktop =", create);
const end = backend.indexOf("\n\t\tconst page =", start);
assert.ok(start > create && end > start, "context creation boundaries must exist");
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const contextForTab = new AsyncFunction(
  "snapshot", "adopted", "desktopRenders", "connectDesktop", "contexts",
  "tabKey", "prepareContext", "opened", "desktopChannel", backend.slice(start, end) + "\nreturn context;",
);

async function attempt(profile, attached, { adopted = false, connectError = false } = {}) {
  const native = { kind: "native" };
  const headless = { kind: "headless" };
  const page = { context: () => native, isClosed: () => false };
  let fallbacks = 0;
  let context;
  let error;
  try {
    context = await contextForTab(
      { profileId: profile, threadId: "fixture-thread", tabId: "fixture-tab" },
      adopted ? { page } : undefined,
      async () => attached,
      async () => {
        if (connectError) throw new Error("fixture native attach failure");
        return { page };
      },
      { contextFor: async () => { fallbacks++; return headless; } },
      () => "fixture-tab", async () => {}, [], { available: false },
    );
  } catch (cause) { error = cause; }
  return { context, error, fallbacks };
}

let result = await attempt("default", false);
assert.equal(result.error, undefined);
assert.equal(result.context?.kind, "headless", "missing native host retains upstream fallback");
assert.equal(result.fallbacks, 1);

result = await attempt("default", true);
assert.equal(result.context?.kind, "native");
assert.equal(result.fallbacks, 0);

result = await attempt("default", false, { adopted: true });
assert.equal(result.context?.kind, "native", "adopted native popups remain usable");
assert.equal(result.fallbacks, 0);

result = await attempt("default", true, { connectError: true });
assert.match(result.error?.message ?? "", /fixture native attach failure/);
assert.equal(result.fallbacks, 0, "connection failure must propagate");

for (const profile of [undefined, "incognito"]) {
  result = await attempt(profile, false);
  assert.equal(result.error, undefined);
  assert.equal(result.context?.kind, "headless", "other profiles retain upstream behavior");
  assert.equal(result.fallbacks, 1);
}
console.log("PASS: 6 Default/native context cases; upstream fallback and errors preserved");

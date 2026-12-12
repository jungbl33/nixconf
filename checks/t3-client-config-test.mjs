// Importing the compiled getter loads a preload helper that requires document.
// Inspect the shipped JS object literal's direct properties without depending on
// chunk names or minified exports.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const directory = process.argv[2];
const EXPECTED_CLERK_PUBLISHABLE_KEY = "pk_live_Y2xlcmsudDMuY29kZXMk";
const EXPECTED_CLERK_JWT_TEMPLATE = "t3-relay";
const EXPECTED_RELAY_URL = "https://relay.t3.codes";
const TARGET_KEYS = new Set(["clerkPublishableKey", "clerkJwtTemplate", "relayUrl"]);

function findEnclosingObjectStart(bundle, pos) {
  let braceDepth = 0;
  for (let i = pos - 1; i >= 0; i -= 1) {
    const ch = bundle[i];
    if (ch === "}") {
      braceDepth += 1;
    } else if (ch === "{") {
      if (braceDepth === 0) return i;
      braceDepth -= 1;
    }
  }
  return -1;
}

function findMatchingBraceEnd(bundle, start) {
  let depth = 0;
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
      if (depth === 0) return i + 1;
    }
  }
  return -1;
}

function splitTopLevelProperties(body) {
  const members = [];
  let start = 0;
  let brace = 0;
  let bracket = 0;
  let paren = 0;
  let quote = null;
  for (let i = 0; i < body.length; i += 1) {
    const ch = body[i];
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
      brace += 1;
    } else if (ch === "}") {
      brace -= 1;
    } else if (ch === "[") {
      bracket += 1;
    } else if (ch === "]") {
      bracket -= 1;
    } else if (ch === "(") {
      paren += 1;
    } else if (ch === ")") {
      paren -= 1;
    } else if (ch === "," && brace === 0 && bracket === 0 && paren === 0) {
      members.push(body.slice(start, i));
      start = i + 1;
    }
  }
  if (start < body.length) members.push(body.slice(start));
  return members;
}

function parseDirectProperties(objText) {
  const props = {};
  const body = objText.slice(1, -1);
  for (const rawMember of splitTopLevelProperties(body)) {
    const member = rawMember.trim();
    if (!member) continue;
    const match = member.match(
      /^(?:(["'])([^"']+)\1|([A-Za-z_$][\w$]*))\s*:\s*(.+)$/s,
    );
    if (!match) continue;
    const key = match[2] ?? match[3];
    if (!TARGET_KEYS.has(key)) continue;
    const rawValue = match[4].trim();
    const valMatch = rawValue.match(/^(?:[\w$]+\(\s*)?([`"'])([^`"']*)\1\s*\)?$/s);
    props[key] = valMatch ? valMatch[2].trim() : null;
  }
  return props;
}

function extractConnectConfigs(bundle) {
  const configs = [];
  const seenRanges = new Set();
  let cursor = 0;
  while ((cursor = bundle.indexOf("clerkPublishableKey", cursor)) !== -1) {
    const start = findEnclosingObjectStart(bundle, cursor);
    if (start === -1) {
      cursor += 1;
      continue;
    }
    const end = findMatchingBraceEnd(bundle, start);
    if (end === -1) {
      cursor += 1;
      continue;
    }
    const rangeKey = `${start}:${end}`;
    if (!seenRanges.has(rangeKey) && !/^\s*=(?!=)/.test(bundle.slice(end))) {
      seenRanges.add(rangeKey);
      const props = parseDirectProperties(bundle.slice(start, end));
      if (
        Object.hasOwn(props, "clerkPublishableKey") &&
        (Object.keys(props).length >= 2 || props.clerkPublishableKey !== null)
      ) {
        configs.push(props);
      }
    }
    cursor += "clerkPublishableKey".length;
  }
  return configs;
}

function validateConfig(config) {
  assert.equal(config.clerkPublishableKey, EXPECTED_CLERK_PUBLISHABLE_KEY);
  assert.equal(config.clerkJwtTemplate, EXPECTED_CLERK_JWT_TEMPLATE);
  assert.equal(typeof config.relayUrl, "string");
  assert.equal(new URL(config.relayUrl).origin, EXPECTED_RELAY_URL);
}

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

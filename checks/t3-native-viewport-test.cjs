// Run with the pinned Electron, a private T3_NATIVE_TEST_DIR, and no real profile.
// Exercises unmodified upstream viewport publication and client coordinate
// conversion against an actual native page. It does not test T3 Connect's UI.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { createRequire } = require("node:module");
const { pathToFileURL } = require("node:url");
const { app, BrowserWindow } = require("electron");
process.on("uncaughtException", error => { console.error(error); app.exit(1); });

assert.ok(process.env.T3_NATIVE_TEST_DIR, "an isolated user-data directory is required");
app.setPath("userData", path.join(process.env.T3_NATIVE_TEST_DIR, "profile"));
const [backendPath, surfacePath] = process.argv.slice(-2);
const backend = fs.readFileSync(backendPath, "utf8");
const surface = fs.readFileSync(surfacePath, "utf8");
const upstreamRequire = createRequire(backendPath);

function declaration(source, name, indent) {
  const start = source.indexOf(`${indent}const ${name} =`);
  assert.ok(start >= 0, `${name} declaration exists`);
  const end = source.indexOf(`\n${indent}};`, start);
  assert.ok(end > start, `${name} boundary exists`);
  return source.slice(start, end + indent.length + 3);
}
const measurementStart = backend.indexOf("\tconst readDesktopViewport =");
const measurementEnd = backend.indexOf("\tconst applyZoom =", measurementStart);
assert.ok(measurementStart >= 0 && measurementEnd > measurementStart);
const timeout = /^const DESKTOP_VIEWPORT_READ_TIMEOUT = (.+);$/m.exec(backend);
assert.ok(timeout, "upstream viewport timeout exists");
const pointStart = surface.indexOf("  const pagePoint =");
const bodyStart = surface.indexOf("=> {", pointStart) + 4;
const bodyEnd = surface.indexOf("\n  };", bodyStart);
assert.ok(pointStart >= 0 && bodyEnd > bodyStart);
const point = new Function(
  "canvasRef", "viewportRef", "hasFrameRef", "controlRef", "clientX", "clientY", "clamp",
  surface.slice(bodyStart, bodyEnd),
);
const rect = { left: 10, top: 20, width: 640, height: 640 };
const canvas = { width: 450, height: 350, getBoundingClientRect: () => rect };
const viewportRef = { current: null };
const controlRef = { current: { controller: "you" } };
const at = (x, y) => point({ current: canvas }, viewportRef, { current: true }, controlRef, x, y, false);
const messages = [];
const tab = { desktop: {}, page: { viewportSize: () => null },
  desktopViewport: null, desktopViewportRead: Promise.resolve(null), desktopViewportNext: null,
  viewers: new Set([{ push: m => messages.push(m) }]) };

const waitUntil = async (check) => {
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline) {
    if (await check()) return;
    await new Promise(resolve => setTimeout(resolve, 20));
  }
  throw new Error("native viewport event did not arrive");
};

app.whenReady().then(async () => {
  const [Effect, Option] = await Promise.all(["effect/Effect", "effect/Option"].map(
    name => import(pathToFileURL(upstreamRequire.resolve(name)).href),
  ));
  const publish = new Function(
    "runPromise", "promise", "timeoutOption", "map", "getOrNull", "asRecord$1", "DESKTOP_VIEWPORT_READ_TIMEOUT",
    backend.slice(measurementStart, measurementEnd) + "\n" +
      declaration(backend, "broadcastViewport", "\t") + "\nreturn broadcastViewport;",
  )(Effect.runPromise, Effect.promise, Effect.timeoutOption, Effect.map, Option.getOrNull,
    value => value && typeof value === "object" && !Array.isArray(value) ? value : null,
    JSON.parse(timeout[1]));
  assert.equal(at(100, 100), null, "client refuses pointer input before a viewport arrives");

  const window = new BrowserWindow({ show: true, width: 900, height: 700, useContentSize: true,
    webPreferences: { sandbox: true } });
  await window.loadURL("data:text/html," + encodeURIComponent(`<!doctype html>
    <style>body{margin:0}input{position:absolute;left:80px;top:100px;width:240px;height:40px}</style>
    <input id="entry" aria-label="Remote input fixture"><output id="result"></output>`));
  const debuggee = window.webContents.debugger;
  debuggee.attach("1.3");
  const listeners = new Map();
  const session = { send: (method, params) => debuggee.sendCommand(method, params),
    on: (name, handler) => listeners.set(name, handler) };
  debuggee.on("message", (_event, name, params) => listeners.get(name)?.(params));
  tab.cdp = session;
  const evaluate = async expression => (await session.send("Runtime.evaluate", {
    expression, returnByValue: true,
  })).result.value;

  // Execute upstream's native event registration and viewer publication without
  // starting a T3 backend or reading any existing browser profile.
  const start = backend.indexOf('\t\tif (desktop) {\n\t\t\tconst remeasure =');
  const end = backend.indexOf("\n\t\tconst isMainNavigation =", start);
  assert.ok(start >= 0 && end > start, "native viewer hook exists exactly once");
  const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
  await new AsyncFunction("desktop", "tab", "cdp", "broadcastViewport", "constVoid",
    backend.slice(start, end))(true, tab, session, publish, () => {});
  const initial = "\n\t\tbroadcastViewport(tab).catch(constVoid);";
  assert.equal(backend.split(initial).length - 1, 1, "viewer attachment publishes its initial viewport");
  new Function("tab", "broadcastViewport", "constVoid", initial)(tab, publish, () => {});
  await waitUntil(() => messages.length > 0);
  const baseDpr = await evaluate("devicePixelRatio");

  for (const zoom of [1, 1.25]) {
    window.webContents.setZoomFactor(zoom);
    await waitUntil(async () => Math.abs(await evaluate("devicePixelRatio") - baseDpr * zoom) < 0.01);
    await publish(tab);
    const viewport = messages.at(-1);
    assert.deepEqual({ width: viewport.width, height: viewport.height }, await evaluate("({width:innerWidth,height:innerHeight})"));
    viewportRef.current = viewport;
    const box = await evaluate("(()=>{const r=document.querySelector('#entry').getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()");
    const fit = Math.min(rect.width / canvas.width, rect.height / canvas.height);
    const width = canvas.width * fit, height = canvas.height * fit;
    const mapped = at(rect.left + (rect.width-width)/2 + box.x/viewport.width*width,
      rect.top + (rect.height-height)/2 + box.y/viewport.height*height);
    assert.ok(mapped);
    assert.ok(Math.abs(mapped.x-box.x)<0.01 && Math.abs(mapped.y-box.y)<0.01);
    await session.send("Input.dispatchMouseEvent", { type: "mousePressed", x: mapped.x, y: mapped.y, button: "left", clickCount: 1 });
    await session.send("Input.dispatchMouseEvent", { type: "mouseReleased", x: mapped.x, y: mapped.y, button: "left", clickCount: 1 });
    await session.send("Input.insertText", { text: "remote-control-check" });
    assert.match(await evaluate("document.querySelector('#entry').value"), /remote-control-check/);
  }

  window.webContents.setZoomFactor(1);
  await waitUntil(async () => Math.abs(await evaluate("devicePixelRatio") - baseDpr) < 0.01);
  const previousSize = await evaluate("({width:innerWidth,height:innerHeight})");
  messages.length = 0;
  window.setContentSize(713, 537);
  // X11 device scaling can round the requested window size. Viewers need the
  // page's actual CSS viewport, not the dimensions requested from the window.
  await waitUntil(async () => {
    const size = await evaluate("({width:innerWidth,height:innerHeight})");
    return size.width !== previousSize.width && size.height !== previousSize.height &&
      messages.some(m => m.width === size.width && m.height === size.height);
  });
  controlRef.current = { controller: "another-viewer" };
  assert.equal(at(100, 100), null, "client still rejects input without ownership");
  const headless = [];
  await publish({ desktop: null, page: { viewportSize: () => ({ width: 1280, height: 800 }) },
    zoomFactor: 2, viewers: new Set([{ push: m => headless.push(m) }]) });
  assert.deepEqual(headless, [{ _tag: "viewport", width: 640, height: 400 }]);
  window.destroy();
  console.log(`PASS: unmodified upstream native idle/resize publication; actual pointer+text at 100%/125%; ownership and headless zoom preserved; Electron ${process.versions.electron}`);
  app.exit(0);
}).catch(error => { console.error(error); app.exit(1); });

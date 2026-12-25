// loading_check.js <site dir> [<pictures folder>] — what the web client's page
// shows until the app draws (page/loading.js), in headless Chrome against the
// stub server, each file held or failed as a line would: nothing for the first
// second, then "Loading Visor…", gone once the app is there; when app.wasm,
// a module or main.js doesn't come, that it couldn't be loaded, with a Try
// again that opens it. With a folder, pictures of both, light and dark.
//
//   node tools/isomer/e2e/loading_check.js "$(bazel cquery -c opt --output=files //applications/visor_web:visor_web_site)"
const { spawn } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");
const [site, pictures] = process.argv.slice(2);
if (!site) { console.error("usage: loading_check.js <site dir> [<pictures folder>]"); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const work = fs.mkdtempSync(path.join(os.tmpdir(), "loading-check-"));
const sitePort = 20000 + Math.floor(Math.random() * 20000), port = sitePort + 1;
const server = spawn("python3", [path.join(__dirname, "stub_server.py"), site, String(sitePort)], { stdio: "ignore" });
const chrome = process.env.CHROME || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : "google-chrome");
const browser = spawn(chrome, ["--headless=new", "--disable-gpu", "--use-mock-keychain", "--password-store=basic",
  `--remote-debugging-port=${port}`, "--window-size=1100,800", `--user-data-dir=${path.join(work, "profile")}`, "about:blank"], { stdio: "ignore" });
const finish = async (code) => {
  browser.kill(); server.kill();
  await sleep(500);
  try { fs.rmSync(work, { recursive: true, force: true }); } catch (_) {}
  process.exit(code);
};

(async () => {
  let targets = null;
  for (let i = 0; i < 150 && !targets; i++) { await sleep(200); try { targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json(); } catch (_) {} }
  if (!targets) { console.log("[loading] FAIL  headless Chrome did not start"); return finish(1); }
  const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await new Promise((r) => (ws.onopen = r));
  let id = 0; const pending = new Map();
  // What becomes of a request: "go", "hold" (until released), "missing" (a 404) or "fail".
  let fate = () => "go", held = [];
  const send = (method, params = {}) => new Promise((r) => { const n = ++id; pending.set(n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); return; }
    if (m.method !== "Fetch.requestPaused") return;
    const { requestId, request } = m.params, what = fate(new URL(request.url).pathname);
    if (what === "hold") held.push(requestId);
    else if (what === "missing") send("Fetch.fulfillRequest", { requestId, responseCode: 404 });
    else if (what === "fail") send("Fetch.failRequest", { requestId, errorReason: "InternetDisconnected" });
    else send("Fetch.continueRequest", { requestId });
  };
  const release = () => { for (const requestId of held.splice(0)) send("Fetch.continueRequest", { requestId }); };
  const evaluate = async (expression) => ((await send("Runtime.evaluate", { expression, returnByValue: true })).result || {}).result?.value;
  const until = async (expression, seconds = 40) => {
    for (let waited = 0; waited < seconds * 1000; waited += 100) { if (await evaluate(expression)) return true; await sleep(100); }
    return false;
  };
  const failed = [];
  const check = (ok, name, got) => {
    console.log((ok ? "[loading] ok    " : "[loading] FAIL  ") + name + (ok || got === undefined ? "" : ": " + JSON.stringify(got)));
    if (!ok) failed.push(name);
  };
  const picture = async (name) => {
    if (!pictures) return;
    fs.mkdirSync(pictures, { recursive: true });
    for (const [size, width, height] of [["phone", 390, 844], ["wide", 1100, 800]]) {
      for (const scheme of ["light", "dark"]) {
        await send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 2, mobile: size === "phone" });
        await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: scheme }] });
        await sleep(300);
        fs.writeFileSync(path.join(pictures, `${name}-${size}-${scheme}.png`), Buffer.from((await send("Page.captureScreenshot")).result.data, "base64"));
      }
    }
    await send("Emulation.clearDeviceMetricsOverride");
    await send("Emulation.setEmulatedMedia", { features: [] });
  };
  await send("Page.enable"); await send("Runtime.enable");
  await send("Network.enable"); await send("Network.setCacheDisabled", { cacheDisabled: true });
  await send("Fetch.enable", { patterns: [{ urlPattern: "*" }] });
  const open = async () => { await send("Page.navigate", { url: "about:blank" }); await send("Page.navigate", { url: `http://127.0.0.1:${sitePort}/` }); };
  const APP = `document.body.innerText.includes("Past two billion")`, BOX = `document.getElementById("loading")`;

  // The app held back: nothing at first, then that it loads, then the app alone.
  fate = (name) => (name.endsWith("/app.wasm") ? "hold" : "go");
  await open();
  await until(`!!${BOX}`);
  // By the page's own clock, not this script's: how the animation stands at each moment.
  const seen = (ms) => evaluate(`(() => { const [a] = ${BOX}.getAnimations(); a.pause(); a.currentTime = ${ms}; const o = getComputedStyle(${BOX}).opacity; a.play(); return o; })()`);
  const at = [await seen(0), await seen(950), await seen(1300)];
  check(at.join() === "0,0,1", "nothing shows for the first second, then it does", at);
  check(await evaluate(`${BOX}.innerText.trim() === "Loading Visor…"`), "it says the app is loading");
  check(await until(`document.querySelector("#loading img").naturalWidth === 160`, 5), "with the icon");
  check(await until(`getComputedStyle(${BOX}).opacity === "1"`, 5), "and stays while the app is on its way");
  await picture("loading");
  check(held.length === 1, "the app was held back", held.length);
  fate = () => "go"; release();
  check(await until(APP), "the app opens once it is there");
  check(await evaluate(`!${BOX}`), "and what said so is gone");

  // What doesn't come is said, and Try again opens the app.
  for (const [file, how] of [["/app.wasm", "missing"], ["/app.wasm", "fail"], ["/runtime/boot.js", "fail"], ["/storage.js", "fail"], ["/main.js", "missing"]]) {
    fate = (name) => (name.endsWith(file) ? how : "go");
    await open();
    const said = await until(`/couldn't be loaded/.test(document.body.innerText)`, 15);
    await sleep(500);
    check(said && !await evaluate(`/Loading Visor/.test(document.body.innerText)`), `${file} (${how}): it couldn't be loaded`, await evaluate("document.body.innerText"));
    check(!await evaluate(`!!document.getElementById("iso-error")`), `${file} (${how}): and nothing else over it`, await evaluate(`document.getElementById("iso-error")?.innerText`));
    if (file === "/app.wasm" && how === "fail") await picture("failed");
    fate = () => "go";
    const spot = await evaluate(`(() => { const a = document.querySelector("#loading a"); if (!a) return null; const r = a.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
    if (spot) for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, ...spot, button: "left", clickCount: 1 });
    check(!!spot && await until(APP), `${file} (${how}): Try again opens the app`);
  }
  console.log(failed.length ? `[loading] ${failed.length} failed` : "[loading] all ok");
  finish(failed.length ? 1 : 0);
})().catch((e) => { console.error(e); finish(1); });

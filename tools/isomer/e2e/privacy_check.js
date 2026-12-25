// privacy_check.js <site dir> — what the web client leaves in the browser,
// in headless Chrome against the stub server, asked for a password: it
// removes what earlier versions stored (and another page's stays), the
// password typed in signs in and is nowhere in localStorage, sessionStorage,
// IndexedDB, the cookies or the caches, and is asked for again when the page
// opens again; its field is none a browser offers to save; and the client
// refuses to run inside another page. A password typed for one computer goes
// to no other; and a picture sent, opened and attached is drawn, under the
// page's policy. Everything here is at 127.0.0.1, in a
// profile of its own, gone at the end.
//
//   node tools/isomer/e2e/privacy_check.js "$(bazel cquery -c opt --output=files //applications/visor_web:visor_web_site)"
const { spawn } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");
const built = process.argv[2];
if (!built) { console.error("usage: privacy_check.js <site dir>"); process.exit(2); }
const PASSWORD = "pearl-grove-71", EARLIER = "earlier-28", TITLE = "Past two billion";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const work = fs.mkdtempSync(path.join(os.tmpdir(), "privacy-check-"));
const site = path.join(work, "site");
fs.cpSync(built, site, { recursive: true, dereference: true });
fs.chmodSync(site, 0o755);
fs.writeFileSync(path.join(site, "seed.html"), '<!doctype html><link rel="icon" href="data:,"><title>Another page</title>');
fs.writeFileSync(path.join(site, "frame.html"), '<!doctype html><link rel="icon" href="data:,"><iframe src="./index.html" style="width:400px;height:600px"></iframe>');
const sitePort = 20000 + Math.floor(Math.random() * 20000), port = sitePort + 1;
const server = spawn("python3", [path.join(__dirname, "stub_server.py"), site, String(sitePort), "--password", PASSWORD], { stdio: "ignore" });
const chrome = process.env.CHROME || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : "google-chrome");
const browser = spawn(chrome, ["--headless=new", "--disable-gpu", "--use-mock-keychain", "--password-store=basic",
  `--remote-debugging-port=${port}`, "--window-size=412,900", `--user-data-dir=${path.join(work, "profile")}`, "about:blank"], { stdio: "ignore" });
const finish = async (code) => {
  browser.kill(); server.kill();
  await sleep(500);
  try { fs.rmSync(work, { recursive: true, force: true }); } catch (_) {}
  process.exit(code);
};

(async () => {
  let targets = null;
  for (let i = 0; i < 150 && !targets; i++) { await sleep(200); try { targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json(); } catch (_) {} }
  if (!targets) { console.log("[privacy] FAIL  headless Chrome did not start"); return finish(1); }
  const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await new Promise((r) => (ws.onopen = r));
  let id = 0; const pending = new Map(); const problems = [];
  let onPaused = () => {}, onChooser = () => {};
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); return; }
    const p = m.params || {};
    if (m.method === "Fetch.requestPaused") { onPaused(p); return; }
    if (m.method === "Page.fileChooserOpened") { onChooser(p); return; }
    if (m.method === "Runtime.exceptionThrown") problems.push("uncaught: " + ((p.exceptionDetails.exception && p.exceptionDetails.exception.description) || p.exceptionDetails.text).split("\n")[0]);
    // The password refused and the stub's made-up address are the test's own doing.
    if (m.method === "Log.entryAdded" && p.entry.level === "error" && !/401/.test(p.entry.text) && !/(stub|other)\.visor\.test/.test(p.entry.url || "")) problems.push(`console: ${p.entry.text} ${p.entry.url || ""}`);
  };
  const send = (method, params = {}) => new Promise((r) => { const n = ++id; pending.set(n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  const evaluate = async (expression) => ((await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true })).result || {}).result?.value;
  const until = async (expression, seconds = 40) => {
    for (let waited = 0; waited < seconds * 1000; waited += 250) { if (await evaluate(expression)) return true; await sleep(250); }
    return false;
  };
  const open = (page) => send("Page.navigate", { url: `http://127.0.0.1:${sitePort}/${page}` });
  await send("Page.enable"); await send("Runtime.enable"); await send("Log.enable");
  const failed = [];
  const check = (ok, name, got) => {
    console.log((ok ? "[privacy] ok    " : "[privacy] FAIL  ") + name + (ok || got === undefined ? "" : ": " + JSON.stringify(got)));
    if (!ok) failed.push(name);
  };
  // Clicks an element, as a person would; false where there is none.
  const click = async (element) => {
    if (!await until(`!!(${element})`, 10)) return false;
    await evaluate(`(${element}).scrollIntoView({ block: "center" })`);
    await sleep(400);
    const spot = await evaluate(`(() => { const r = (${element}).getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
    for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, ...spot, button: "left", clickCount: 1 });
    await sleep(600);
    return true;
  };
  // Types into a field as a person does: a click where it is drawn, then the
  // keys. A field a click doesn't reach (focus() from script does) gets nothing.
  const type = async (field, text) => {
    if (!await click(field)) return false;
    await send("Input.insertText", { text });
    await sleep(300);
    return (await evaluate(`document.activeElement === (${field})`)) === true;
  };
  // All this origin holds, as one text.
  const HELD = `(async () => {
    const all = { local: { ...localStorage }, session: { ...sessionStorage }, cookie: document.cookie, databases: {}, caches: await caches.keys() };
    for (const { name } of await indexedDB.databases()) {
      const db = await new Promise((r, no) => { const o = indexedDB.open(name); o.onsuccess = () => r(o.result); o.onerror = no; });
      for (const store of db.objectStoreNames) {
        const rows = await new Promise((r) => { const out = [], c = db.transaction(store).objectStore(store).openCursor();
          c.onsuccess = () => { const at = c.result; if (!at) return r(out); out.push([at.key, at.value]); at.continue(); }; });
        const bytes = (v) => v instanceof Uint8Array || v instanceof ArrayBuffer ? new TextDecoder("latin1").decode(v) : v;
        all.databases[name + "/" + store] = JSON.stringify(rows, (_, v) => bytes(v));
      }
      db.close();
    }
    return JSON.stringify(all);
  })()`;

  /** Whether the client's own database (page/storage.js) has this setting. */
  const inOwn = async (key) => (JSON.parse(JSON.parse(await evaluate(HELD)).databases["visor-web/settings"] || "[]")).some(([name]) => name.replace(/^secret\./, "") === key);

  // Something an earlier version stored, and another page's.
  await open("seed.html"); await until(`document.title === "Another page"`);
  await evaluate(`(async () => {
    localStorage.setItem("visor.a", "${EARLIER}");
    localStorage.setItem("another", "stays");
    const db = await new Promise((r) => { const o = indexedDB.open("isomer-files", 1); o.onupgradeneeded = () => o.result.createObjectStore("files"); o.onsuccess = () => r(o.result); });
    await new Promise((r) => { const t = db.transaction("files", "readwrite"), s = t.objectStore("files");
      s.put("${EARLIER}", ["/app.wasm", "messages.sqlite"]); s.put("stays too", ["/another/app.wasm", "file"]); t.oncomplete = r; });
    db.close();
  })()`);

  const FIELD = `document.querySelector('input[placeholder="Password"]')`;
  await open("index.html");
  check(await until(`!!(${FIELD})`), "the page asks for the computer's password");
  const cleaned = await evaluate(HELD);
  check(!cleaned.includes(EARLIER), "removes what earlier versions stored", cleaned);
  check(cleaned.includes("stays") && cleaned.includes("stays too"), "another page's is still there", cleaned);

  check(await type(FIELD, PASSWORD), "a click and the keyboard reach its field");
  const masked = async (field) => evaluate(`(() => { const f = ${field}; return f && { type: f.type, mask: getComputedStyle(f).webkitTextSecurity, typed: f.value.length, asTyped: f.autocapitalize === "off" || f.autocapitalize === "none", spelled: f.spellcheck }; })()`);
  const isMasked = (f) => f && f.type === "text" && f.mask === "disc" && f.typed === PASSWORD.length && f.asTyped && !f.spelled;
  const field = await masked(FIELD);
  check(isMasked(field), "its field is masked, left as typed, and none a browser offers to save", field);
  const button = (words) => `[...document.querySelectorAll("button, [role=button], [data-tap]")].filter((x) => x.textContent.trim() === ${JSON.stringify(words)}).pop()`;
  const marked = (id) => `(() => { const all = [...document.querySelectorAll('[data-testid="${id}"]')].pop(); return all && (all.querySelector("input, [role=switch], button") || all); })()`;
  const SETTINGS = `document.querySelector('button[aria-label="Settings"]')`;
  const signIn = async () => {
    await until(`!!(${FIELD})`);
    await type(FIELD, PASSWORD);
    await click(button("Sign In"));
    return until(`document.body.innerText.includes(${JSON.stringify(TITLE)})`);
  };
  check(await click(button("Sign In")), "there is a Sign In button");
  check(await until(`document.body.innerText.includes(${JSON.stringify(TITLE)})`), "the password signs in");
  await sleep(1500);
  const held = await evaluate(HELD);
  check(await inOwn("hosts"), "the computer is kept", held);
  check(!/visor/i.test(await evaluate(`JSON.stringify({ ...localStorage })`)), "and nothing of Visor's is in localStorage", held);
  check(!held.includes(PASSWORD) && !held.includes("stub-token"), "neither the password nor a token is anywhere in the browser", held);
  check(!held.includes(TITLE), "nor are the sessions", held);

  await open("index.html?again");
  check(await until(`!!(${FIELD}) && !(${FIELD}).value`), "opened again, the page asks for it again");
  check(await evaluate(`/Password for Stub/.test(document.body.innerText) && document.body.innerText.includes("Sent to ") && document.body.innerText.includes("127.0.0.1:${sitePort}")`),
    "and says the address it goes to, not the computer's name alone");

  // Two computers: the first in the list answers late, while the second's
  // password is typed. Every request is held here, and seen.
  const OTHER = "http://other.visor.test";
  const asked = [], late = [];
  let holding = true;
  onPaused = ({ requestId, request }) => {
    asked.push({ url: request.url, bearer: request.headers.Authorization || request.headers.authorization || "" });
    if (!request.url.startsWith(OTHER)) return holding ? late.push(requestId) : send("Fetch.continueRequest", { requestId });
    const signedIn = asked.at(-1).bearer.includes(PASSWORD);
    return send("Fetch.fulfillRequest", { requestId, responseCode: request.method === "OPTIONS" ? 204 : signedIn ? 503 : 401,
      responseHeaders: Object.entries({ Origin: "*", Headers: "Authorization, *", Methods: "*" }).map(([n, value]) => ({ name: "Access-Control-Allow-" + n, value })),
      body: Buffer.from('{"error":"wrong password","id":"other-server"}').toString("base64") });
  };
  const inStore = (change) => evaluate(`new Promise((done) => { const o = indexedDB.open("visor-web"); o.onsuccess = () => {
    const t = o.result.transaction("settings", "readwrite"), s = t.objectStore("settings"); (${change})(s); t.oncomplete = () => { o.result.close(); done(true); }; }; })`);
  await open("seed.html"); await until(`document.title === "Another page"`);
  await inStore(`(s) => { for (const key of ["hosts", "secret.hosts"]) { const got = s.get(key); got.onsuccess = () => {
    if (!got.result) return;
    const [own] = JSON.parse(got.result);
    s.put(JSON.stringify([own, { ...own, id: "other", name: "Other", address: "${OTHER}", paths: [], serverID: "", lastPath: "" }]), key); }; } }`);
  await send("Fetch.enable", { patterns: [{ urlPattern: "*/api/*" }] });
  await open("index.html?two");
  const asks = (name) => `[...document.querySelectorAll("*")].some((x) => x.children.length === 0 && x.textContent.trim() === "Password for ${name}")`;
  check(await until(asks("Other")), "of two computers, the one that asks first is asked for");
  await type(FIELD, PASSWORD);
  holding = false;
  for (const requestId of late.splice(0)) send("Fetch.continueRequest", { requestId });
  await until(`performance.getEntriesByType("resource").some((x) => x.name.includes("127.0.0.1:${sitePort}/api/hello") && x.responseEnd)`, 20);
  await sleep(2500);
  check(await evaluate(asks("Other")) && await evaluate(`(${FIELD}).value`) === PASSWORD, "the other asks meanwhile: the sheet and what is typed stay");
  await click(button("Sign In")); await sleep(1000);
  const sentTo = asked.filter((x) => x.bearer.includes(PASSWORD)).map((x) => new URL(x.url).origin);
  check(sentTo.length > 0 && sentTo.every((x) => x === OTHER), "the password goes to the one it was typed for, and to no other", asked);
  check(await until(asks("Stub")) && await evaluate(`(${FIELD}).value`) === "", "then the other is asked for, its field empty");
  if (process.env.PRIVACY_CHECK_DEBUG) console.log(JSON.stringify(asked));
  await send("Fetch.disable"); onPaused = () => {};
  await open("seed.html"); await until(`document.title === "Another page"`);
  await inStore(`(s) => { for (const key of ["hosts", "secret.hosts"]) { const got = s.get(key); got.onsuccess = () => {
    if (got.result) s.put(JSON.stringify(JSON.parse(got.result).filter((x) => x.id !== "other")), key); }; } }`);
  await open("index.html?one");

  // Settings' own two: messages kept when asked for, and gone when not.
  await signIn();
  check(await click(SETTINGS) && await click(marked("settings-keep-messages")), "Settings has Keep Messages");
  check(await inOwn("keepMessages"), "turned on, that is kept");
  await open("index.html?kept"); await signIn(); await sleep(1500);
  const withMessages = await evaluate(HELD);
  check(withMessages.includes(TITLE), "then the sessions are kept", withMessages);
  check(!withMessages.includes(PASSWORD) && !withMessages.includes("stub-token"), "and still no password");
  await click(SETTINGS); await click(marked("settings-keep-messages"));
  check(await until(`!!(${FIELD}) && !(${FIELD}).value`), "turned off, the page starts again");
  const without = await evaluate(HELD);
  check(!without.includes(TITLE) && !(await inOwn("keepMessages")), "and they are gone", without);
  await signIn();
  await evaluate(`new Promise((done) => { const o = indexedDB.open("visor-web"); o.onsuccess = () => {
    const t = o.result.transaction("settings", "readwrite"); t.objectStore("settings").put("dark", "appearance"); t.oncomplete = () => { o.result.close(); done(); }; }; })`);
  await click(SETTINGS); await click(marked("settings-remove-data"));
  check(await click(button("Remove")), "Remove Visor's Data asks first");
  await sleep(3000);
  const removed = await evaluate(HELD);
  check(!(await inOwn("appearance")) && !(await inOwn("removeAll")), "then all of it goes", removed);
  check(removed.includes("stays too"), "and another page's is still there", removed);

  // Pictures under the page's policy: one in a message, opened large, and one
  // attached, each seen by its colour on the screen (stub_server.py's PICTURE).
  await open("index.html?pictures"); await signIn();
  const seen = async (colour) => evaluate(`new Promise((done) => {
    const shot = new Image();
    shot.onerror = () => done({ count: -1 });
    shot.onload = () => {
      const canvas = document.createElement("canvas"); canvas.width = shot.width; canvas.height = shot.height;
      const drawing = canvas.getContext("2d"); drawing.drawImage(shot, 0, 0);
      const all = drawing.getImageData(0, 0, shot.width, shot.height).data, wanted = ${JSON.stringify(colour)};
      let count = 0, at = null;
      for (let i = 0; i < all.length; i += 4) if (wanted.every((c, n) => Math.abs(all[i + n] - c) < 40)) { count++; at = at || [i / 4 % shot.width, Math.floor(i / 4 / shot.width)]; }
      done({ count, at });
    };
    shot.src = "data:image/png;base64,${(await send("Page.captureScreenshot", { format: "png" })).result.data}";
  })`);
  const appears = async (colour, atLeast) => {
    let found;
    for (let i = 0; i < 40; i++) { found = await seen(colour); if (found.count >= atLeast) return found; await sleep(250); }
    console.log("[privacy]       " + JSON.stringify(found));
    return null;
  };
  const SENT = [230, 20, 200], ATTACHED = [20, 200, 230];
  await click(`[...document.querySelectorAll("*")].filter((x) => x.children.length === 0 && x.textContent.trim() === "Pictures").pop()`);
  const small = await appears(SENT, 1000);
  check(small, "a picture in a message is drawn");
  if (small) for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, x: small.at[0] + 15, y: small.at[1] + 15, button: "left", clickCount: 1 });
  await sleep(1000);
  check(small && await appears(SENT, small.count * 1.5), "and opened large");
  await open("index.html?attached"); await signIn();
  await click(`[...document.querySelectorAll("*")].filter((x) => x.children.length === 0 && x.textContent.trim() === "Long lines").pop()`);
  const picked = path.join(work, "attached.png");
  fs.writeFileSync(picked, Buffer.from(await (await fetch(`http://127.0.0.1:${sitePort}/stub/picture?attached`)).arrayBuffer()));
  await send("Page.setInterceptFileChooserDialog", { enabled: true });
  await send("DOM.enable");
  const chooser = new Promise((opened) => { onChooser = opened; });
  await click(marked("attach"));
  await click(`[...document.querySelectorAll("*")].filter((x) => x.children.length === 0 && x.textContent.trim() === "Files").pop()`);
  const chosen = await Promise.race([chooser, sleep(10000)]);
  check(chosen, "Attach opens the browser's file chooser");
  if (chosen) await send("DOM.setFileInputFiles", { files: [picked], backendNodeId: chosen.backendNodeId });
  check(await appears(ATTACHED, 500), "a picture attached is drawn");
  await send("Page.setInterceptFileChooserDialog", { enabled: false });

  // The other place one is typed: adding a computer (the fixture's sheet).
  const FORM = `document.querySelector('input[placeholder="Only if the computer asks"]')`;
  await open("index.html?fixture=snapshot&screen=connect");
  const ADDRESS = `document.querySelector('input[placeholder^="Paste the code"]')`;
  await until(`!!(${ADDRESS})`);
  await type(ADDRESS, "studio.example");
  await until(`!!(${FORM})`, 10);
  await type(FORM, PASSWORD);
  const inForm = await masked(FORM);
  check(isMasked(inForm), "so is Add Computer's", inForm);

  await open("frame.html");
  check(await until(`/doesn't open inside another page/.test(document.querySelector("iframe")?.contentDocument?.body?.textContent || "")`, 15), "inside another page it doesn't open");
  const unexpected = problems.filter((p) => !/opened by another page/.test(p));
  check(!unexpected.length, "nothing uncaught, nothing the page's policy blocked", unexpected);
  console.log(failed.length ? "[privacy] FAILED" : "[privacy] all passed");
  return finish(failed.length ? 1 : 0);
})();

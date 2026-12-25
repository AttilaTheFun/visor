// The web client's page: its services in the browser, then the app.
import { FILES_KEY, clean, makeSettings, openKept, removeAtNextStart } from "./storage.js";

// Never inside another page, nor opened by one that keeps hold of it: either
// could reach what this one holds, or draw over it. Another site can't get
// around this; a page of this same host can (GitHub Pages has no header to forbid it).
if (window.top !== window.self || window.opener) {
  document.body.textContent = "Visor doesn't open inside another page. Open its address in a tab of its own.";
  throw new Error("opened by another page");
}

// Surface uncaught errors on the page (no devtools on a phone).
const showError = (message) => {
  let box = document.getElementById("iso-error");
  if (!box) { box = document.createElement("pre"); box.id = "iso-error"; box.style.cssText = "position:fixed;left:8px;right:8px;bottom:8px;max-height:40%;overflow:auto;margin:0;padding:10px;font:12px monospace;color:#fff;background:#b00;border-radius:8px;z-index:2000;white-space:pre-wrap"; document.body.appendChild(box); }
  box.textContent += message + "\n";
};
window.addEventListener("error", (e) => showError((e.message || String(e.error)) + (e.error && e.error.stack ? "\n" + String(e.error.stack).split("\n").slice(0, 6).join("\n") : "")));
window.addEventListener("unhandledrejection", (e) => showError("unhandled: " + (e.reason && e.reason.stack ? String(e.reason.stack).split("\n").slice(0, 6).join("\n") : String(e.reason))));

// --- The client's services (libraries/visor_services), in the browser ---

// Before anything else: removes what earlier versions stored, and the
// messages this one kept, unless they still are to be.
const kept = await openKept(window.indexedDB);
const place = { kept, storage: localStorage, database: window.indexedDB, wasmPath: new URL("./app.wasm", document.baseURI).pathname };
await clean(place).catch((error) => showError("What Visor kept in this browser couldn't all be removed (" + error + "). Clear this site's data in the browser's settings."));
const stored = makeSettings(kept);
// The app is loaded only now. What can't be loaded is said (loading.js), and
// the page goes no further.
const [{ boot }, { Dependencies }] = await Promise.all([import("./runtime/boot.js"), import("./app_bridge.js")])
  .catch((error) => { window.visorLoading.failed(error); return new Promise(() => {}); });

// Settings: held by the page, and the few that may be kept in the browser (storage.js).
// The snapshot tests' fixture switch, from the page's URL
// (?fixture=snapshot&screen=chat): for this page load only.
const launch = new URLSearchParams(location.search);
const launchOverrides = {};
if (launch.get("fixture")) launchOverrides["fixture"] = launch.get("fixture");
if (launch.get("screen")) launchOverrides["fixture.screen"] = launch.get("screen");
// What the client tells the servers it reports to: this page's name,
// build and system. The build is the release's (MODULE.bazel's and
// the apps' plists'), bumped with them.
const host = { "host.deviceName": "Web", "host.appVersion": "0.104.1", "host.platform": "web", "host.browser": "1" };
const settings = {
  get(key) { return key in host ? host[key] : key in launchOverrides ? launchOverrides[key] : stored.get(key); },
  set(key, value) {
    // Settings › Remove Visor's Data from This Browser, and Keep Messages
    // turned off: what goes, goes as the page starts again (storage.js).
    if (key === "host.removeAll") { removeAtNextStart(kept).then(() => location.replace(location.pathname)); return; }
    stored.set(key, value);
    if (key === "keepMessages" && value !== "1") kept.written().then(() => location.reload());
  },
};

// Served beside the server itself — a reverse proxy that fronts this
// site and Visor Server's API at one origin (`https://proxy.example/
// visor/` and `…/visor/api`, say): with no computer saved yet, this
// origin is the computer, found by its `/api/hello` (answered, or
// asking for the password). GitHub Pages has no `/api/hello`, and
// nothing happens there. The fixture never looks.
// (Since visor 0.23 the computers are kept under "secret.hosts", moved
// there from "hosts" on first read: either means some are saved.)
if (!settings.get("hosts") && !settings.get("secret.hosts") && !launch.get("fixture")) {
  try {
    const root = location.origin + location.pathname.replace(/\/[^/]*$/, "");
    const r = await fetch(root + "/api/hello", { cache: "no-store" });
    if (r.ok || r.status === 401) {
      const hello = r.ok ? await r.json().catch(() => null) : null;
      const id = "origin-" + Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => b.toString(16).padStart(2, "0")).join("");
      settings.set("hosts", JSON.stringify([{ id, name: (hello && hello.host) || location.host, address: root, provider: "visor", everConnected: false, secret: "" }]));
    }
  } catch (_) {}
}

// Sockets: one WebSocket per id; events queue up and `next` hands them
// out one at a time ("open", "message <text>", "close <reason>",
// "error <reason>"), rejecting once the socket is gone.
const sockets = new Map();
let nextID = 1;
const socket = {
  open(url) {
    const id = nextID++;
    const entry = { ws: null, events: [], waiter: null, closed: false };
    const push = (event) => {
      if (entry.closed) return;
      if (entry.waiter) { const w = entry.waiter; entry.waiter = null; w.resolve(event); }
      else entry.events.push(event);
    };
    const finish = () => {
      entry.closed = true;
      if (entry.waiter) { const w = entry.waiter; entry.waiter = null; w.reject(new Error("socket closed")); }
    };
    try {
      const ws = new WebSocket(url);
      entry.ws = ws;
      ws.onopen = () => push("open");
      ws.onmessage = (m) => push("message " + (typeof m.data === "string" ? m.data : ""));
      ws.onerror = () => push("error connection failed");
      ws.onclose = (e) => { push("close " + (e.reason || ("code " + e.code))); finish(); };
    } catch (error) {
      push("error " + String(error));
      finish();
    }
    sockets.set(id, entry);
    return id;
  },
  send(id, text) { const entry = sockets.get(id); if (entry && entry.ws && entry.ws.readyState === 1) entry.ws.send(text); },
  disconnect(id) {
    const entry = sockets.get(id);
    if (!entry) return;
    try { entry.ws && entry.ws.close(); } catch (_) {}
    entry.closed = true;
    if (entry.waiter) { const w = entry.waiter; entry.waiter = null; w.reject(new Error("socket closed")); }
    sockets.delete(id);
  },
  delay(milliseconds) { return new Promise((resolve) => setTimeout(resolve, milliseconds)); },
  next(id) {
    const entry = sockets.get(id);
    if (!entry) return Promise.reject(new Error("no such socket"));
    if (entry.events.length) {
      const event = entry.events.shift();
      if (entry.closed && !entry.events.length) sockets.delete(id);
      return Promise.resolve(event);
    }
    if (entry.closed) { sockets.delete(id); return Promise.reject(new Error("socket closed")); }
    return new Promise((resolve, reject) => { entry.waiter = { resolve, reject }; });
  },
};

// HTTPS: fetch; a non-2xx status is an error carrying the body.
const http = {
  async request(method, url, body, authorization) {
    const r = await fetch(url, { method, headers: { Authorization: "Bearer " + authorization, ...(body ? { "Content-Type": "application/json" } : {}) }, body: body || undefined });
    const text = await r.text();
    if (!r.ok) throw new Error("HTTP " + r.status + ": " + text.slice(0, 200));
    return text;
  },
};

const dependencies = {
  socket: Dependencies.socketBridge(() => socket),
  http: Dependencies.httpBridge(() => http),
  settings: Dependencies.settingsBridge(() => settings),
};
boot({ canvas: document.getElementById("canvas"), wasmURL: "./app.wasm", bundleIdentifier: FILES_KEY, rendererName: "react", dependencies, documentScroll: true })
  .then(({ container }) => window.visorLoading.done(container), (error) => window.visorLoading.failed(error));

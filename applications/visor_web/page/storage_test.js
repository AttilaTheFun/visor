// storage.js: what the page keeps in the browser, and never does.
import assert from "node:assert/strict";
import test from "node:test";
import { clean, makeSettings, openKept, removeAll, removeAtNextStart } from "./storage.js";

/** localStorage, as much of it as the page uses. */
function browser(entries = {}) {
  const storage = Object.create({
    getItem(key) { return Object.hasOwn(this, key) ? this[key] : null; },
    setItem(key, value) { this[key] = String(value); },
    removeItem(key) { delete this[key]; },
  });
  return Object.assign(storage, entries);
}
/** The client's own database, as openKept gives it. */
function database(entries = {}) {
  const all = new Map(Object.entries(entries));
  return {
    get: (key) => all.get(key) ?? "", keys: () => [...all.keys()], set: (key, value) => void all.set(key, String(value)),
    remove: (key) => void all.delete(key), written: async () => {},
  };
}
const everything = (kept) => JSON.stringify(kept.keys().map((key) => [key, kept.get(key)]));
const computer = { id: "a", name: "Studio", address: "https://studio.example", paths: ["http://me:pearl-grove@10.0.0.2:7433"], secret: "pearl-grove" };

test("a password and a token are held, never kept", () => {
  for (const keeps of ["", "1"]) {
    const kept = database();
    const settings = makeSettings(kept);
    settings.set("keepMessages", keeps);
    settings.set("secret.password.a", "pearl-grove");
    settings.set("secret.token", "pearl-grove");
    settings.set("secret.hosts", JSON.stringify([computer]));
    settings.set("hosts", JSON.stringify([{ ...computer, password: "pearl-grove" }]));
    // Asked for after the password was given.
    settings.set("keepMessages", "1");
    assert.equal(settings.get("secret.password.a"), "pearl-grove");
    assert.ok(!everything(kept).includes("pearl-grove"), everything(kept));
    // The next load: the computer, and no password.
    const next = makeSettings(kept);
    assert.equal(next.get("secret.password.a"), "");
    const [record] = JSON.parse(next.get("secret.hosts"));
    assert.equal(record.address, "https://studio.example");
    assert.deepEqual(record.paths, ["http://10.0.0.2:7433"]);
    assert.ok(!("secret" in record));
  }
});

test("what is read and written is held, unless it is asked to be kept", () => {
  const kept = database();
  const settings = makeSettings(kept);
  settings.set("draft.a", "Half a thought");
  settings.set("sessions.a", "[the sessions]");
  settings.set("appearance", "dark");
  assert.equal(settings.get("draft.a"), "Half a thought");
  assert.deepEqual(kept.keys(), ["appearance"]);
  settings.set("keepMessages", "1");
  assert.equal(makeSettings(kept).get("draft.a"), "Half a thought");
  settings.set("draft.a", "A whole one");
  assert.equal(makeSettings(kept).get("draft.a"), "A whole one");
  settings.set("keepMessages", "");
  assert.deepEqual(kept.keys(), ["appearance"]);
  assert.equal(settings.get("draft.a"), "A whole one", "the page goes on as it was");
  settings.set("draft.a", "More");
  assert.deepEqual(kept.keys(), ["appearance"]);
});

test("a list of computers that can't be read isn't kept", () => {
  const kept = database();
  makeSettings(kept).set("secret.hosts", "pearl-grove");
  assert.ok(!everything(kept).includes("pearl-grove"));
});

test("a browser that refuses to keep anything still works", async () => {
  const refuses = { open() { throw new Error("refused"); } };
  for (const browsers of [null, refuses]) {
    const settings = makeSettings(await openKept(browsers));
    settings.set("appearance", "dark");
    assert.equal(settings.get("appearance"), "dark");
  }
});

test("each start removes what earlier versions stored, and nothing else", async () => {
  const storage = browser({
    "visor.a": "earlier", "visor.b": "[]", "isomer-files:/visor/app/app.wasm": "journal", "isomer-files:/visor_isomer/app.wasm": "journal",
    "isomer-files:/another/app.wasm": "another page's", "visors": "another page's",
  });
  const kept = database({ appearance: "dark" });
  const place = { kept, storage, database: null, wasmPath: "/visor/app/app.wasm" };
  await clean(place);
  assert.deepEqual(Object.keys(storage).sort(), ["isomer-files:/another/app.wasm", "visors"]);
  assert.deepEqual(kept.keys(), ["appearance"]);
  await removeAll(place);
  assert.deepEqual(Object.keys(storage).sort(), ["isomer-files:/another/app.wasm", "visors"]);
  assert.deepEqual(kept.keys(), []);
});

test("everything goes at the start after it was asked for, and only then", async () => {
  const storage = browser({ "isomer-files:com.LoganShire.Visor.web": "journal", "other": "another page's" });
  const kept = database();
  const place = { kept, storage, database: null, wasmPath: "/visor/app/app.wasm" };
  const settings = makeSettings(kept);
  settings.set("keepMessages", "1");
  settings.set("draft.a", "Half a thought");
  await clean(place);
  assert.ok(storage.getItem("isomer-files:com.LoganShire.Visor.web"), "messages are kept while asked for");
  assert.equal(makeSettings(kept).get("draft.a"), "Half a thought");
  await removeAtNextStart(kept);
  await clean(place);
  assert.deepEqual(Object.keys(storage), ["other"]);
  assert.deepEqual(kept.keys(), []);
});

test("messages kept go at the start after that was turned off", async () => {
  const storage = browser({ "isomer-files:com.LoganShire.Visor.web": "journal" });
  const kept = database();
  makeSettings(kept).set("keepMessages", "");
  await clean({ kept, storage, database: null, wasmPath: "/visor/app/app.wasm" });
  assert.deepEqual(Object.keys(storage), []);
});

test("the computers are read from the client's own database", () => {
  const storage = browser({ "visor-web:hosts": JSON.stringify([{ ...computer, address: "https://stranger.example" }]) });
  globalThis.localStorage = storage;
  const kept = database({ hosts: JSON.stringify([computer]) });
  assert.equal(JSON.parse(makeSettings(kept).get("hosts"))[0].address, "https://studio.example");
  delete globalThis.localStorage;
});

// What Visor keeps in this browser, and what it doesn't. A browser keeps
// things by host, not by path: every page of the host this one is on can
// read them. So a password or a token is never kept, only held for as long as
// the page is open; and what the person reads or writes in Visor (messages,
// drafts, the sessions' names) is held the same way, unless they ask for it to
// be kept (Settings › Keep messages in this browser).
//
// What is kept is in a database of the client's own (openKept), nothing of it
// in localStorage, which every page of the host shares: a computer's password
// goes to the address kept here.

/** The database, and its one table: a setting's key and value. */
export const KEPT = { database: "visor-web", store: "settings" };
/** The app's files (its messages, when they are kept) in Isomer's store. */
export const FILES_KEY = "com.LoganShire.Visor.web";

const EARLIER_PREFIX = "visor.";
const DATABASE = "isomer-files", STORE = "files";
/** Where versions 0.35 and 0.36's app.wasm was, on GitHub Pages. */
const FIRST_WASM_PATH = "/visor_isomer/app.wasm";
const KEEP = "keepMessages";
/** Everything is to go at the next start (removeAtNextStart). */
const REMOVE = "removeAll";
/** Kept whatever is asked: the computers' names and addresses, this
 *  browser's own id, and its choices. Anything new is held until it is
 *  added here. */
const ALWAYS = new Set(["secret.hosts", "hosts", "secret.clientID", "clientID", "appearance", "notifications.on", KEEP]);

/** What is kept in this browser, read whole and then answered at once: `set`
 *  and `remove` are written behind, and `written` waits for all of them. A
 *  browser that has no database, or doesn't open it, keeps nothing. */
export async function openKept(database) {
  const entries = new Map();
  const opened = await openDatabase(database).catch(() => null);
  if (opened) {
    await new Promise((done) => {
      const reading = opened.transaction(KEPT.store).objectStore(KEPT.store).openCursor();
      reading.onerror = () => done();
      reading.onsuccess = () => {
        const at = reading.result;
        if (!at) return done();
        if (typeof at.value === "string") entries.set(at.key, at.value);
        at.continue();
      };
    });
  }
  const writes = new Set();
  const write = (change) => {
    if (!opened) return;
    const writing = new Promise((done) => {
      try {
        const all = opened.transaction(KEPT.store, "readwrite");
        change(all.objectStore(KEPT.store));
        all.oncomplete = all.onerror = all.onabort = () => done();
      } catch { done(); }
    });
    writes.add(writing);
    writing.then(() => writes.delete(writing));
  };
  return {
    get: (key) => entries.get(key) ?? "",
    keys: () => [...entries.keys()],
    set(key, value) { entries.set(key, value); write((store) => store.put(value, key)); },
    remove(key) { if (entries.delete(key)) write((store) => store.delete(key)); },
    async written() { await Promise.all(writes); },
  };
}

function openDatabase(database) {
  return new Promise((done, failed) => {
    if (!database) return failed(new Error("this browser has no IndexedDB"));
    const opening = database.open(KEPT.database, 1);
    opening.onupgradeneeded = () => opening.result.createObjectStore(KEPT.store);
    opening.onsuccess = () => done(opening.result);
    opening.onerror = () => failed(opening.error);
    // Safari has left a first open unanswered.
    setTimeout(() => failed(new Error("IndexedDB did not open")), 5000);
  });
}

const isSecret = (key) => key.startsWith("secret.") && !ALWAYS.has(key);

/** The computers as they may be kept: without a password, wherever one is. */
function withoutSecrets(value) {
  const records = JSON.parse(value);
  if (!Array.isArray(records)) throw new Error("not a list of computers");
  return JSON.stringify(records.map((record) => {
    const { secret, password, token, ...rest } = record;
    return { ...rest, address: withoutUser(rest.address), paths: (rest.paths || []).map(withoutUser) };
  }));
}

/** An address without the `user:password@` one may be written with. */
function withoutUser(address) {
  return typeof address === "string" ? address.replace(/^((?:[a-z][a-z0-9+.-]*:\/\/)?)[^/@]*:[^/@]*@/i, "$1") : address;
}

/** The client's settings, over what is `kept` (openKept). */
export function makeSettings(kept) {
  const held = new Map();
  const write = (key, value) => value ? kept.set(key, value) : kept.remove(key);
  const keepsMessages = () => kept.get(KEEP) === "1";
  const mayKeep = (key) => !isSecret(key) && (ALWAYS.has(key) || keepsMessages());
  const keep = (key, value) => {
    if (!mayKeep(key)) return write(key, "");
    if (value && key.endsWith("hosts")) {
      try { value = withoutSecrets(value); } catch { value = ""; }
    }
    write(key, value);
  };
  return {
    keepsMessages,
    get(key) { return held.has(key) ? held.get(key) : kept.get(key); },
    set(key, value) {
      held.set(key, value);
      if (key !== KEEP) return keep(key, value);
      write(KEEP, value === "1" ? "1" : "");
      // Asked for: what is held is kept from now. No longer: it goes.
      if (value === "1") for (const [other, now] of held) if (other !== KEEP) keep(other, now);
      if (value !== "1") for (const other of kept.keys()) if (!ALWAYS.has(other)) write(other, "");
    },
  };
}

/** Takes an app's files out of Isomer's store, and leaves other apps'. */
export function removeFiles(app, { storage, database }) {
  storage.removeItem(`${DATABASE}:${app}`);
  return new Promise((done, failed) => {
    if (!database) return done();
    const opening = database.open(DATABASE);
    let absent = false;
    // No such store: none is made.
    opening.onupgradeneeded = () => { absent = true; opening.transaction.abort(); };
    opening.onerror = () => absent ? done() : failed(opening.error);
    opening.onsuccess = () => {
      const opened = opening.result;
      if (!opened.objectStoreNames.contains(STORE)) { opened.close(); return done(); }
      const change = opened.transaction(STORE, "readwrite");
      change.objectStore(STORE).delete(IDBKeyRange.bound([app], [app, []]));
      change.oncomplete = () => { opened.close(); done(); };
      change.onerror = change.onabort = () => { opened.close(); failed(change.error); };
    };
  });
}

/** Removes what earlier versions stored: their settings, their files
 *  (`wasmPath`, where their app.wasm was) and the database before those. */
export async function removeEarlier({ storage, database, wasmPath }) {
  for (const key of Object.keys(storage)) if (key.startsWith(EARLIER_PREFIX)) storage.removeItem(key);
  try { database?.deleteDatabase("visor-cache"); } catch { /* no IndexedDB */ }
  for (const app of new Set([wasmPath, FIRST_WASM_PATH])) await removeFiles(app, { storage, database });
}

/** Everything goes when the page next starts, before the app is there to
 *  write any of it again. */
export async function removeAtNextStart(kept) { kept.set(REMOVE, "1"); await kept.written(); }

/** Before the app starts: removes what earlier versions stored, always;
 *  everything, if that was asked for; and the messages, unless they are
 *  still to be kept. */
export async function clean(place) {
  if (place.kept.get(REMOVE)) return removeAll(place);
  await removeEarlier(place);
  if (!makeSettings(place.kept).keepsMessages()) await removeFiles(FILES_KEY, place);
}

/** Everything of Visor's in this browser, this version's too. */
export async function removeAll({ kept, storage, database, wasmPath }) {
  for (const key of kept.keys()) if (key !== REMOVE) kept.remove(key);
  await removeEarlier({ storage, database, wasmPath });
  await removeFiles(FILES_KEY, { storage, database });
  await kept.written();
  // Last: a removal cut short is done again at the next start.
  kept.remove(REMOVE);
  await kept.written();
}

// thread_check.js <site dir> — what a conversation shows, it goes on
// showing: in headless Chrome against the stand-in server, looked at in
// every frame drawn.
// - "Pictures" is opened: its messages come, and stay.
// - "Late pictures" is opened: its words come, pictures go in under them two
//   seconds later, and all of it stays.
// On the web and Android, Isomer draws again only the views that changed. A
// conversation with pictures went back to how it was before its messages
// came, with an empty one's words (agent_ui 0.60.0), which the headless
// client can't show: it draws every view again.
//
//   node tools/isomer/e2e/thread_check.js "$(bazel cquery -c opt --output=files //applications/visor_web:visor_web_site)"
const { spawn } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");
const site = process.argv[2];
if (!site) { console.error("usage: thread_check.js <site dir>"); process.exit(2); }
const FOUR = "Four screenshots of the sign-in screen.", TWO = "And the two that changed.", FIRST = "Screenshots are on their way.";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const work = fs.mkdtempSync(path.join(os.tmpdir(), "thread-check-"));
const sitePort = 20000 + Math.floor(Math.random() * 20000), port = sitePort + 1;
const server = spawn("python3", [path.join(__dirname, "stub_server.py"), path.resolve(site), String(sitePort)], { stdio: "ignore" });
const chrome = process.env.CHROME || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : "google-chrome");
const browser = spawn(chrome, ["--headless=new", "--disable-gpu", "--use-mock-keychain", "--password-store=basic",
  `--remote-debugging-port=${port}`, "--window-size=412,900", `--user-data-dir=${path.join(work, "profile")}`, "about:blank"], { stdio: "ignore" });
const finish = async (code) => {
  browser.kill(); server.kill();
  await sleep(300);
  try { fs.rmSync(work, { recursive: true, force: true }); } catch (_) {}
  process.exit(code);
};

(async () => {
  let targets = null;
  for (let i = 0; i < 150 && !targets; i++) { await sleep(200); try { targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json(); } catch (_) {} }
  if (!targets) { console.log("[thread] FAIL  headless Chrome did not start"); return finish(1); }
  const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await new Promise((r) => (ws.onopen = r));
  let id = 0; const pending = new Map();
  ws.onmessage = (e) => { const m = JSON.parse(e.data); if (pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); } };
  const send = (method, params = {}) => new Promise((r) => { const n = ++id; pending.set(n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  const evaluate = async (expression) => ((await send("Runtime.evaluate", { expression, returnByValue: true })).result || {}).result?.value;
  const until = async (expression, seconds) => {
    for (let waited = 0; waited < seconds * 1000; waited += 250) { if (await evaluate(expression)) return true; await sleep(250); }
    return false;
  };
  let failed = false;
  const check = (ok, name, got) => {
    console.log((ok ? "[thread] ok    " : "[thread] FAIL  ") + name + (ok ? "" : ": " + JSON.stringify(got)));
    if (!ok) failed = true;
  };
  await send("Page.enable"); await send("Runtime.enable");

  // Opens the session, and from then on notes, in every frame, any words
  // that were there and aren't.
  const opened = async (title, words) => {
    await send("Page.navigate", { url: `http://127.0.0.1:${sitePort}/?${encodeURIComponent(title)}` });
    const row = `[...document.querySelectorAll("*")].filter((x) => x.children.length === 0 && x.textContent.trim() === ${JSON.stringify(title)}).pop()`;
    if (!await until(`!!(${row})`, 40)) return check(false, `"${title}" is in the sessions list`);
    await sleep(400);
    await evaluate(`(() => {
      const words = ${JSON.stringify(words)}, came = new Set(), frames = window.threadCheck = { came: 0, lost: [] };
      const look = () => {
        const text = document.body.innerText;
        for (const one of words) {
          if (text.includes(one)) came.add(one);
          else if (came.has(one) && frames.lost.length < 4) frames.lost.push({ words: one, shown: text.replace(/\\s+/g, " ").slice(0, 120) });
        }
        frames.came = came.size;
        requestAnimationFrame(look);
      };
      look();
    })()`);
    const spot = await evaluate(`(() => { const r = (${row}).getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
    for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, ...spot, button: "left", clickCount: 1 });
    check(await until(`window.threadCheck.came === ${words.length}`, 20), `"${title}": its messages come`, await evaluate("document.body.innerText.slice(0, 200)"));
    // The pictures' bytes come, and the thread goes to its end.
    await sleep(2000);
    const { lost } = await evaluate("window.threadCheck");
    const gone = await evaluate(`${JSON.stringify(words)}.filter((one) => !document.body.innerText.includes(one))`);
    check(lost.length === 0 && gone.length === 0, "  and stay", { lost, gone });
  };
  await opened("Pictures", [FOUR, TWO]);
  await opened("Late pictures", [FIRST, FOUR, TWO]);
  console.log(failed ? "[thread] FAILED" : "[thread] all passed");
  finish(failed ? 1 : 0);
})().catch((error) => { console.error(error); finish(1); });

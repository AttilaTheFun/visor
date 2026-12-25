// What index.html shows until the app draws ("Loading Visor…"), and in its
// place when the app can't be loaded. No module, and before main.js: it is
// there to say so when main.js itself doesn't come.
window.visorLoading = {
  /** The app has started in `container`: gone once something is drawn there. */
  done(container) {
    const gone = () => { if (!container.childElementCount) return false; document.getElementById("loading")?.remove(); return true; };
    if (!gone()) new MutationObserver((_, watch) => { if (gone()) watch.disconnect(); }).observe(container, { childList: true });
  },
  /** It can't be loaded: said, with the reason and a link that opens the page again. */
  failed(reason) {
    const box = document.getElementById("loading");
    if (!box || box.className === "failed") return;
    box.className = "failed";
    box.setAttribute("role", "alert");
    box.querySelector("p").textContent = "Visor couldn't be loaded. Check your connection.";
    const again = document.createElement("a"), why = document.createElement("small");
    again.href = location.href.split("#")[0];
    again.textContent = "Try again";
    why.textContent = String(reason);
    box.append(again, why);
  },
};
// main.js, or a file it needs at once, that didn't come (heard only on the way down).
window.addEventListener("error", (event) => {
  if (event.target instanceof HTMLScriptElement) window.visorLoading.failed("A file of the page didn't load.");
}, true);

// WaveLink for Windows UI. Talks to the Rust side through Tauri's global API.
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = (id) => document.getElementById(id);
let pending = [];          // files waiting for a device choice (drag and drop / Explorer menu)
let state = null;

const gb = (b) => (Number.isFinite(b) ? (b / 1e9).toFixed(2) + " GB" : "size unknown");
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

const clock = (secs) => {
  secs = Math.max(0, Math.round(secs));
  const h = Math.floor(secs / 3600), m = Math.floor((secs % 3600) / 60), s = secs % 60;
  return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(s).padStart(2, "0");
};
const CLOCK = `<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="13" r="8"/><path d="M12 9v4l2 2M10 2h4"/></svg>`;
const initials = (n) => (String(n).replace(/[^A-Za-z0-9 ]/g, "").split(/\s+/).filter(Boolean).map((w) => w[0]).join("").slice(0, 2) || "?").toUpperCase();

function transferRow(t) {
  const pct = Math.min(100, (100 * t.done) / Math.max(1, t.total));
  const elapsed = t.startedMs ? (Date.now() - t.startedMs) / 1000 : 0;
  const left = t.mbPerS > 0 ? (t.total - t.done) / (t.mbPerS * 1e6) : null;
  const timer = `${clock(elapsed)} · ${t.mbPerS.toFixed(1)} MB/s${left !== null && t.done < t.total ? " · ~" + clock(left) + " left" : ""}`;
  return `<li class="xfer">
    <div class="line"><span class="name">${t.incoming ? "Receiving" : "Sending"} ${esc(t.name)}</span><span class="num">${gb(t.done)} / ${gb(t.total)}</span></div>
    <div class="bar"><div style="width:${pct.toFixed(1)}%"></div></div>
    <div class="line"><span class="clock">${CLOCK}${timer}</span>
      ${t.cancellable ? `<button class="small-btn" data-cancel="${esc(t.id)}">Cancel</button>` : `<span class="mono">ENCRYPTED · RESUMES IF WI-FI DROPS</span>`}</div></li>`;
}

function historyRow(t) {
  let mark = "✓", what = t.incoming ? "Received" : "Sent", tail;
  if (t.state === "done") {
    tail = t.tookSecs != null ? `TOOK ${clock(t.tookSecs)} · ${t.mbPerS.toFixed(1)} MB/s · VERIFIED` : "VERIFIED";
  } else if (t.state === "cancelled") {
    mark = "✕"; tail = "CANCELLED";
  } else {
    mark = "✕"; tail = t.message ? esc(t.message) : "DID NOT FINISH";
  }
  return `<li class="hist"><span class="name"><span class="tick">${mark}</span>${what} ${esc(t.name)}</span><span class="mono">${tail}</span></li>`;
}

async function refresh() {
  state = await invoke("get_state");
  $("me").textContent = `THIS PC · ${state.deviceName}`;
  $("pin").textContent = state.pin.slice(0, 3) + " " + state.pin.slice(3);
  $("firewall").classList.toggle("hidden", state.firewallDone);
  $("notice").classList.toggle("hidden", !state.notice);
  $("noticeText").textContent = state.notice || "";
  $("pendingFiles").textContent = pending.length ? `${pending.length} file(s) ready. Choose a device.` : "";

  $("noPeers").classList.toggle("hidden", state.peers.length > 0);
  $("peerCount").textContent = state.peers.length ? `${state.peers.length} FOUND` : "";
  $("peers").innerHTML = state.peers.map((p) => `
    <li class="peer"><div class="avatar">${esc(initials(p.name))}</div>
      <span class="grow"><b>${esc(p.name)}</b><span class="mono">${esc(p.kind)}${p.v2Port ? "" : " · OLDER VERSION"}</span></span>
      <button data-send="${esc(p.id)}">${pending.length ? "Send here" : "Send →"}</button></li>
    <li><button data-speed="${esc(p.id)}" class="mono link">SPEED TEST WITH ${esc(p.name)}</button></li>`).join("");

  $("transfers").innerHTML = state.transfers.map(transferRow).join("")
    || `<li class="small">Nothing in progress.</li>`;
  $("history").innerHTML = state.history.map(historyRow).join("");
  $("clearHistory").classList.toggle("hidden", state.history.length === 0);
  $("trusted").innerHTML = state.trusted.map((d) => `
    <li class="trusted"><span>${esc(d.deviceName)}</span><button class="mono link" data-forget="${esc(d.fingerprint)}">FORGET</button></li>`).join("");
  showPrompt(state.prompt);
  const web = await invoke("web_state");
  $("qr").innerHTML = web.qrSvg || "";
  $("webUrl").textContent = web.url ? "Scan with the iPhone camera. The code works once and for 10 minutes." : "";
  $("webStop").classList.toggle("hidden", !web.url && web.files.length === 0);
  $("webFiles").innerHTML = web.files.map((f) => `<li class="line"><span class="name">${esc(f.name)}</span><span class="num">${gb(f.size)}</span></li>`).join("");
}

function showPrompt(p) {
  const m = $("modal"), box = $("modalBox");
  if (!p) { m.classList.add("hidden"); box.dataset.id = ""; return; }
  if (box.dataset.id === String(p.id)) return;
  box.dataset.id = String(p.id);
  m.classList.remove("hidden");
  if (p.kind === "confirmCode") {
    box.innerHTML = `<h2>Do the codes match?</h2><p>Check that ${esc(p.peer)} shows this same code:</p>
      <div class="code">${esc(p.code)}</div><p class="small">If the codes differ, someone else may be on the network.</p>
      <div class="row"><button data-no>No</button><button data-yes>Codes match</button></div>`;
  } else if (p.kind === "enterPin") {
    box.innerHTML = `<h2>Pair with ${esc(p.peer)}</h2><p>Open WaveLink on ${esc(p.peer)}, choose "Pair a device", and type the PIN it shows.</p>
      <input type="text" id="pinIn" maxlength="6" inputmode="numeric" autocomplete="off">
      <div class="row"><button data-no>Cancel</button><button data-pin>Pair</button></div>`;
    setTimeout(() => $("pinIn") && $("pinIn").focus(), 50);
  } else if (p.kind === "approveBrowser") {
    box.innerHTML = `<h2>Allow this browser?</h2><p>A browser on ${esc(p.what)} scanned your QR code and wants to send and receive files.</p>
      <p class="small">Only allow it if it is your device.</p>
      <div class="row"><button data-no>Don't allow</button><button data-yes>Allow</button></div>`;
  } else if (p.kind === "acceptOffer") {
    box.innerHTML = `<h2>Receive from ${esc(p.peer)}?</h2>
      <p>${p.files} file(s), ${gb(p.totalBytes)}. Free space here: ${gb(p.freeBytes)}.</p>
      <p class="small">Keep this PC awake and on the same Wi-Fi until it finishes.</p>
      <div class="row"><button data-no>Decline</button><button data-yes>Accept</button></div>`;
  }
}

document.addEventListener("click", async (e) => {
  const t = e.target.closest("button") || e.target;
  try {
    if (t.dataset.send) {
      if (pending.length) { await invoke("send_to", { peerId: t.dataset.send, paths: pending }); pending = []; }
      else await invoke("pick_and_send", { peerId: t.dataset.send });
    } else if (t.dataset.speed) {
      $("speedResult").textContent = "Running a 30-second speed test with test data (nothing from your disk)…";
      $("speedResult").textContent = await invoke("speed_test", { peerId: t.dataset.speed });
    } else if (t.dataset.cancel) await invoke("cancel_transfer", { id: t.dataset.cancel });
    else if (t.dataset.forget) await invoke("forget_device", { fingerprint: t.dataset.forget });
    else if (t.hasAttribute("data-yes")) await invoke("answer_prompt", { id: +$("modalBox").dataset.id, yes: true });
    else if (t.hasAttribute("data-no")) await invoke("answer_prompt", { id: +$("modalBox").dataset.id, yes: false });
    else if (t.hasAttribute("data-pin")) await invoke("answer_prompt", { id: +$("modalBox").dataset.id, yes: true, pin: $("pinIn").value.replace(/\D/g, "") });
    else if (t.id === "newPin") await invoke("new_pin");
    else if (t.id === "noticeOk") await invoke("clear_notice");
    else if (t.id === "openDownloads") await invoke("open_downloads");
    else if (t.id === "fwAllow") await invoke("allow_firewall");
    else if (t.id === "webShare") await invoke("web_share", { pick: true });
    else if (t.id === "webQr" || t.id === "webQr2") {
      await invoke("web_share", { pick: false });
      $("iphone").scrollIntoView({ behavior: "smooth", block: "center" });
    } else if (t.id === "clearHistory") await invoke("clear_history");
    else if (t.id === "webStop") await invoke("web_stop");
  } catch (err) {
    $("speedResult").textContent = String(err);
  }
  refresh();
});

// Theme button: Auto (follows Windows), Light or Dark, remembered on this PC.
(function () {
  const order = ["auto", "light", "dark"], names = { auto: "Auto", light: "Light", dark: "Dark" };
  const icons = {
    auto: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 3a9 9 0 0 0 0 18z" fill="currentColor"/></svg>',
    light: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg>',
    dark: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M21 13A9 9 0 1 1 11 3a7 7 0 0 0 10 10z"/></svg>' };
  const get = () => { try { return localStorage.getItem("wl-theme") || "auto"; } catch (_) { return "auto"; } };
  const apply = (t) => {
    if (t === "auto") delete document.documentElement.dataset.theme; else document.documentElement.dataset.theme = t;
    $("theme").innerHTML = icons[t] + names[t];
    $("theme").setAttribute("aria-label", "Theme: " + names[t] + ". Change theme");
  };
  $("theme").addEventListener("click", (e) => {
    e.stopPropagation();
    const next = order[(order.indexOf(get()) + 1) % 3];
    try { if (next === "auto") localStorage.removeItem("wl-theme"); else localStorage.setItem("wl-theme", next); } catch (_) {}
    apply(next);
  });
  apply(get());
})();

$("autostart").addEventListener("change", async (e) => { await invoke("set_autostart", { on: e.target.checked }); });
listen("state-changed", refresh);
// Highlight the drop zone while files are dragged over the window.
listen("tauri://drag-enter", () => $("drop").classList.add("over"));
listen("tauri://drag-leave", () => $("drop").classList.remove("over"));
listen("tauri://drag-drop", () => $("drop").classList.remove("over"));
listen("send-request", (e) => { pending = e.payload || []; refresh(); });
invoke("get_autostart").then((on) => ($("autostart").checked = on));
setInterval(refresh, 1000); // also ticks the transfer timer
refresh();

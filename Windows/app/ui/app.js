// WaveLink for Windows UI. Talks to the Rust side through Tauri's global API.
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = (id) => document.getElementById(id);
let pending = [];          // files waiting for a device choice (drag and drop / Explorer menu)
let state = null;

const gb = (b) => (b / 1e9).toFixed(2) + " GB";
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

async function refresh() {
  state = await invoke("get_state");
  $("me").textContent = `This PC: ${state.deviceName}`;
  $("pin").textContent = state.pin.slice(0, 3) + " " + state.pin.slice(3);
  $("firewall").classList.toggle("hidden", state.firewallDone);
  $("notice").classList.toggle("hidden", !state.notice);
  $("noticeText").textContent = state.notice || "";
  $("pendingFiles").textContent = pending.length ? `${pending.length} file(s) ready. Choose a device below.` : "";

  $("noPeers").classList.toggle("hidden", state.peers.length > 0);
  $("peers").innerHTML = state.peers.map((p) => `
    <li><span class="grow"><b>${esc(p.name)}</b> <span class="small">${esc(p.kind)}${p.v2Port ? "" : " · older version"}</span></span>
      <button data-send="${esc(p.id)}">${pending.length ? "Send here" : "Choose files"}</button>
      <button data-speed="${esc(p.id)}" class="link">Speed test</button></li>`).join("");

  $("transfers").innerHTML = state.transfers.map((t) => `
    <li><span class="grow">${t.incoming ? "↓" : "↑"} ${esc(t.name)}<br>
      <span class="small">${gb(t.done)} of ${gb(t.total)} · ${t.mbPerS.toFixed(1)} MB/s</span>
      <div class="bar"><div style="width:${Math.min(100, (100 * t.done) / t.total).toFixed(1)}%"></div></div></span></li>`).join("")
    || `<li class="small">Nothing in progress.</li>`;
  $("history").innerHTML = state.history.map((t) => `
    <li><span class="grow">${t.state === "done" ? "✓" : "✗"} ${t.incoming ? "Received" : "Sent"} ${esc(t.name)}${t.message ? " · " + esc(t.message) : ""}</span></li>`).join("");
  $("trusted").innerHTML = state.trusted.map((d) => `
    <li><span class="grow">${esc(d.deviceName)}</span><button class="link" data-forget="${esc(d.fingerprint)}">Forget</button></li>`).join("");
  showPrompt(state.prompt);
  const web = await invoke("web_state");
  $("qr").innerHTML = web.qrSvg || "";
  $("webUrl").textContent = web.url ? "Scan with the iPhone camera. The code works once and for 10 minutes." : "";
  $("webStop").classList.toggle("hidden", !web.url && web.files.length === 0);
  $("webFiles").innerHTML = web.files.map((f) => `<li><span class="grow">${esc(f.name)}</span><span class="small">${gb(f.size)}</span></li>`).join("");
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
  const t = e.target;
  try {
    if (t.dataset.send) {
      if (pending.length) { await invoke("send_to", { peerId: t.dataset.send, paths: pending }); pending = []; }
      else await invoke("pick_and_send", { peerId: t.dataset.send });
    } else if (t.dataset.speed) {
      $("speedResult").textContent = "Running a 30-second speed test with test data (nothing from your disk)…";
      $("speedResult").textContent = await invoke("speed_test", { peerId: t.dataset.speed });
    } else if (t.dataset.forget) await invoke("forget_device", { fingerprint: t.dataset.forget });
    else if (t.hasAttribute("data-yes")) await invoke("answer_prompt", { id: +$("modalBox").dataset.id, yes: true });
    else if (t.hasAttribute("data-no")) await invoke("answer_prompt", { id: +$("modalBox").dataset.id, yes: false });
    else if (t.hasAttribute("data-pin")) await invoke("answer_prompt", { id: +$("modalBox").dataset.id, yes: true, pin: $("pinIn").value.replace(/\D/g, "") });
    else if (t.id === "newPin") await invoke("new_pin");
    else if (t.id === "noticeOk") await invoke("clear_notice");
    else if (t.id === "openDownloads") await invoke("open_downloads");
    else if (t.id === "fwAllow") await invoke("allow_firewall");
    else if (t.id === "webShare") await invoke("web_share", { pick: true });
    else if (t.id === "webQr") await invoke("web_share", { pick: false });
    else if (t.id === "webStop") await invoke("web_stop");
  } catch (err) {
    $("speedResult").textContent = String(err);
  }
  refresh();
});

$("autostart").addEventListener("change", async (e) => { await invoke("set_autostart", { on: e.target.checked }); });
listen("state-changed", refresh);
listen("send-request", (e) => { pending = e.payload || []; refresh(); });
invoke("get_autostart").then((on) => ($("autostart").checked = on));
setInterval(refresh, 1500);
refresh();

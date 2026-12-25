// Measures the browser page's own upload code against a real WaveLink page server on this
// machine (no network in between): how fast it can go and where the time is spent.
// cargo run --release --example web_bench -- /tmp/in   then   node webpage/tests/upload.bench.js PORT TOKEN MB
"use strict";
const fs = require("fs"), path = require("path"), crypto = require("crypto");
require(path.join(__dirname, "..", "hash.js"));
const [port, token, mb] = [process.argv[2], process.argv[3], Number(process.argv[4] || 512)];
const base = `http://127.0.0.1:${port}`;
const html = fs.readFileSync(path.join(__dirname, "..", "index.html"), "utf8");
const grab = (name) => {
  const i = html.indexOf(`async function ${name}(`);
  let d = 0;
  for (let k = html.indexOf("{", i); k < html.length; k++) {
    if (html[k] === "{") d++; else if (html[k] === "}" && --d === 0) return html.slice(i, k + 1);
  }
};
let session = "";
async function api(method, p, body, extra, signal) {
  const headers = Object.assign({ "X-WaveLink-Session": session }, extra || {});
  if (body && !(body instanceof ArrayBuffer)) { headers["Content-Type"] = "application/json"; body = JSON.stringify(body); }
  const r = await fetch(base + p, { method, headers, body, signal });
  const t = await r.text(); let data = {}; try { data = JSON.parse(t); } catch (_) {}
  return { status: r.status, data };
}
(async () => {
  const s1 = await api("POST", "/api/session", { token });
  for (;;) { const r = await api("GET", "/api/session/" + s1.data.request); if (r.data.session) { session = r.data.session; break; } await new Promise((r) => setTimeout(r, 50)); }
  const file = crypto.randomBytes(mb * 1024 * 1024);
  const f = { name: "bench.bin", size: file.length, lastModified: Date.now(), slice: (a, b) => ({ arrayBuffer: async () => file.buffer.slice(file.byteOffset + a, file.byteOffset + b) }) };
  let tHash = 0, tCrc = 0;
  class TimedSha extends WLHash.Sha256 { update(d) { const t = performance.now(); super.update(d); tHash += performance.now() - t; return this; } }
  const crc = (b) => { const t = performance.now(); const c = WLHash.crc32c(b); tCrc += performance.now() - t; return c; };
  const el = () => ({ textContent: "", style: {} });
  const ui = { text: el(), bar: el(), spd: el(), clk: el(), cancelled: false, t0: Date.now() };
  if (process.env.LANES) ui.lanes = Number(process.env.LANES); // 1 = one piece at a time
  let ok = false;
  const env = { api, readPiece: async (ff, o, l) => ff.slice(o, o + l).arrayBuffer(), size: String, clock: String, finish: () => { ok = true; },
    PIECE: 16 * 1024 * 1024, WLHash: { Sha256: TimedSha, crc32c: crc } };
  const upload = new Function(...Object.keys(env), grab("upload") + "; return upload;")(...Object.values(env));
  const t0 = performance.now();
  await upload(f, ui);
  const secs = (performance.now() - t0) / 1000;
  const MBs = file.length / 1e6 / secs;
  console.log(JSON.stringify({ ok, lanes: ui.lanes || 3, MB: file.length / 1e6, seconds: +secs.toFixed(2), MBps: +MBs.toFixed(1),
    jsSha256Seconds: +(tHash / 1000).toFixed(2), jsCrcSeconds: +(tCrc / 1000).toFixed(2) }));
})().catch((e) => { console.error(e); process.exit(1); });

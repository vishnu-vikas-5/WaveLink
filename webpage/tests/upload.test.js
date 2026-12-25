// Runs the page's own upload() against an in-memory server that drops connections, and checks
// that the file arrives whole, the SHA-256 matches, and retries do not hash the file again.
// node webpage/tests/upload.test.js
"use strict";
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const assert = require("assert");
require(path.join(__dirname, "..", "hash.js"));

const html = fs.readFileSync(path.join(__dirname, "..", "index.html"), "utf8");
const grab = (name) => {
  const i = html.indexOf(`async function ${name}(`);
  let depth = 0, j = html.indexOf("{", i);
  for (let k = j; k < html.length; k++) {
    if (html[k] === "{") depth++;
    else if (html[k] === "}" && --depth === 0) return html.slice(i, k + 1);
  }
  throw new Error("not found: " + name);
};

const PIECE = 1024 * 1024; // smaller pieces so the test is quick
function makeServer(failEvery, cancelAfter, parallel) {
  const st = { received: 0, data: null, puts: 0, fails: 0, cancelled: false, generation: 0, maxFlying: 0, flying: 0 };
  return {
    st,
    async api(method, p, body) {
      if (method === "PUT") { st.flying++; st.maxFlying = Math.max(st.maxFlying, st.flying); }
      try { return await this.handle(method, p, body); } finally { if (method === "PUT") st.flying--; }
    },
    async handle(method, p, body) {
      await new Promise((r) => setTimeout(r, method === "PUT" ? 3 : 1));
      if (method === "POST" && p === "/api/upload") {
        if (!st.data) st.data = Buffer.alloc(body.size);
        st.generation++;
        return { status: 200, data: { id: "x", received: st.received, parallel } };
      }
      if (st.cancelled) return { status: 410, data: { message: "Cancelled on the other device." } };
      if (method === "PUT") {
        st.puts++;
        if (cancelAfter && st.puts > cancelAfter) { st.cancelled = true; return { status: 410, data: { message: "Cancelled on the other device." } }; }
        if (failEvery && st.puts % failEvery === 0) { st.fails++; throw new Error("connection dropped"); }
        const off = Number(new URL("http://h" + p).searchParams.get("offset"));
        // Like the real servers: a piece that arrives early waits for the one before it.
        const gen = st.generation;
        while (parallel && off > st.received && st.generation === gen && !st.cancelled) await new Promise((r) => setTimeout(r, 1));
        if (off !== st.received || st.generation !== gen) return { status: 409, data: { received: st.received } };
        const b = Buffer.from(body);
        b.copy(st.data, off);
        st.received += b.length;
        return { status: 200, data: { received: st.received } };
      }
      if (method === "POST" && p.endsWith("/finish")) {
        const want = crypto.createHash("sha256").update(st.data).digest("hex");
        return { status: 200, data: { ok: body.sha256 === want } };
      }
      throw new Error("unexpected " + method + " " + p);
    },
  };
}

async function run(sizeBytes, failEvery, parallel) {
  const file = crypto.randomBytes(sizeBytes);
  const f = { name: "a.bin", size: file.length, lastModified: 1, slice: (a, b) => ({ arrayBuffer: async () => file.buffer.slice(file.byteOffset + a, file.byteOffset + b) }) };
  const server = makeServer(failEvery, 0, parallel);
  let hashedBytes = 0;
  const RealSha = WLHash.Sha256;
  class CountingSha extends RealSha { update(d) { hashedBytes += d.length; return super.update(d); } }
  const el = () => ({ textContent: "", style: {} });
  const ui = { text: el(), bar: el(), spd: el(), clk: el(), cancelled: false, t0: Date.now() };
  let finished = false;
  const env = {
    api: server.api.bind(server), readPiece: async (ff, off, len) => ff.slice(off, off + len).arrayBuffer(),
    size: (b) => String(b), clock: (s) => String(s), finish: () => { finished = true; }, PIECE,
    WLHash: { Sha256: CountingSha, crc32c: WLHash.crc32c },
  };
  const upload = new Function(...Object.keys(env), grab("upload") + "; return upload;")(...Object.values(env));
  for (let attempt = 0; attempt < 100 && !finished; attempt++) {
    try { await upload(f, ui); } catch (e) { if (e.fatal) throw e; }
  }
  assert.ok(finished, "upload finished");
  assert.strictEqual(server.st.received, file.length);
  assert.ok(server.st.data.equals(file), "same bytes");
  // Every byte hashed exactly once, however many times the connection dropped.
  // (hex() also feeds the 9 to 72 bytes of SHA-256 padding through update.)
  const extra = hashedBytes - file.length;
  assert.ok(extra >= 9 && extra <= 72, `hashed ${hashedBytes} bytes for a ${file.length}-byte file`);
  return server.st;
}

async function cancelledByApp() {
  const file = crypto.randomBytes(6 * PIECE);
  const f = { name: "b.bin", size: file.length, lastModified: 1, slice: (a, b) => ({ arrayBuffer: async () => file.buffer.slice(file.byteOffset + a, file.byteOffset + b) }) };
  const server = makeServer(0, 2, 3);
  const el = () => ({ textContent: "", style: {} });
  const ui = { text: el(), bar: el(), spd: el(), clk: el(), cancelled: false, t0: Date.now() };
  const env = { api: server.api.bind(server), readPiece: async (ff, off, len) => ff.slice(off, off + len).arrayBuffer(),
    size: String, clock: String, finish: () => {}, PIECE, WLHash };
  const upload = new Function(...Object.keys(env), grab("upload") + "; return upload;")(...Object.values(env));
  let err = null;
  try { await upload(f, ui); } catch (e) { err = e; }
  assert.ok(err && err.fatal, "a cancel from the app stops the page without retrying");
  assert.strictEqual(err.message, "Cancelled on the other device.");
}

(async () => {
  await cancelledByApp();
  console.log("cancel from the app: ok");
  let st = await run(5 * PIECE + 123, 0);
  console.log("no drops: ok, puts", st.puts);
  st = await run(9 * PIECE + 7, 3);
  console.log("drop every 3rd piece: ok, drops", st.fails, "puts", st.puts);
  st = await run(PIECE, 2);
  console.log("one piece with drops: ok");
  st = await run(11 * PIECE + 5, 0, 3);
  assert.ok(st.maxFlying >= 2, "pieces travel at once");
  console.log("three at once: ok, most at once", st.maxFlying);
  st = await run(13 * PIECE + 9, 4, 3);
  console.log("three at once with drops: ok, drops", st.fails, "puts", st.puts);
  console.log("PASS");
})().catch((e) => { console.error(e); process.exit(1); });

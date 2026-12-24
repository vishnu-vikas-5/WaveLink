// node webpage/tests/hash.test.js  -- checks the page's hash code against Node's crypto and the shared CRC vectors.
const assert = require("assert");
const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
require(path.join(__dirname, "..", "hash.js"));
const { Sha256, crc32c } = globalThis.WLHash;

for (const len of [0, 1, 55, 56, 63, 64, 65, 119, 120, 1000, 1 << 20]) {
  const data = crypto.randomBytes(len);
  const want = crypto.createHash("sha256").update(data).digest("hex");
  assert.strictEqual(new Sha256().update(data).hex(), want, `one shot ${len}`);
  const h = new Sha256();
  for (let i = 0; i < len; i += 37) h.update(data.subarray(i, i + 37));
  assert.strictEqual(h.hex(), want, `incremental ${len}`);
}
const vectors = JSON.parse(fs.readFileSync(path.join(__dirname, "..", "..", "protocol", "test-vectors", "crc32c.json")));
for (const v of vectors.vectors) {
  const data = v.ascii !== undefined ? Buffer.from(v.ascii) : Buffer.from(v.hex, "hex");
  assert.strictEqual(crc32c(data), v.crc32c);
}
// Throughput on this machine (Node, not a phone).
const big = crypto.randomBytes(64 << 20);
let t = Date.now(); new Sha256().update(big).hex(); const shaMs = Date.now() - t;
t = Date.now(); crc32c(big); const crcMs = Date.now() - t;
console.log(`ok. JS SHA-256 ${(64 * 1.048576 / (shaMs / 1000)).toFixed(0)} MB/s, CRC32C ${(64 * 1.048576 / (crcMs / 1000)).toFixed(0)} MB/s (Node on this machine)`);

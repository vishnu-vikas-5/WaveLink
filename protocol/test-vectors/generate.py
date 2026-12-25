#!/usr/bin/env python3
"""Generates the v2 test vectors from an independent Python implementation.
Run: python3 -I protocol/test-vectors/generate.py   (writes the .json files next to it)
"""
import base64
import hashlib
import json
import os
import struct

HERE = os.path.dirname(os.path.abspath(__file__))


def crc32c(data: bytes) -> int:
    crc = 0xFFFFFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (0x82F63B78 if crc & 1 else 0)
    return crc ^ 0xFFFFFFFF


def frame(msg_type: int, payload: bytes, flags: int = 0) -> bytes:
    return struct.pack(">IBBHI", 0x41455448, 2, msg_type, flags, len(payload)) + payload


def data_payload(file_index: int, offset: int, data: bytes) -> bytes:
    return struct.pack(">IQI", file_index, offset, crc32c(data)) + data


def sas(fp_a: bytes, fp_b: bytes) -> str:
    a, b = sorted([fp_a, fp_b])
    d = hashlib.sha256(b"WaveLink-SAS-v1" + a + b).digest()
    return "%06d" % (struct.unpack(">I", d[:4])[0] % 1_000_000)


def bitmap(done, n):
    out = bytearray((n + 7) // 8)
    for i in done:
        out[i // 8] |= 0x80 >> (i % 8)
    return base64.b64encode(bytes(out)).decode()


def sanitize(name: str) -> str:
    base = name.replace("\\", "/").split("/")[-1]
    base = "".join(c for c in base if ord(c) >= 0x20 and ord(c) != 0x7F)
    base = base.strip()
    if base in ("", ".", ".."):
        return "file"
    enc = base.encode("utf-8")
    if len(enc) > 255:
        enc = enc[:255]
        while True:
            try:
                return enc.decode("utf-8")
            except UnicodeDecodeError:
                enc = enc[:-1]
    return base


def write(name, obj):
    with open(os.path.join(HERE, name), "w") as f:
        json.dump(obj, f, indent=2)
        f.write("\n")


def main():
    pattern = bytes((i * 7 + 3) & 0xFF for i in range(1000))
    write("crc32c.json", {"algorithm": "CRC-32C (Castagnoli), reflected, init and xorout 0xFFFFFFFF",
                          "vectors": [
        {"ascii": "", "crc32c": crc32c(b"")},
        {"ascii": "123456789", "crc32c": crc32c(b"123456789")},
        {"hex": "00" * 32, "crc32c": crc32c(b"\0" * 32)},
        {"hex": "ff" * 32, "crc32c": crc32c(b"\xff" * 32)},
        {"pattern": "byte[i] = (i*7+3) & 0xff, 1000 bytes", "hex": pattern.hex(), "crc32c": crc32c(pattern)},
    ]})
    assert crc32c(b"123456789") == 0xE3069283

    hello = json.dumps({"deviceId": "d1", "deviceName": "Mac", "deviceType": "mac", "protocolVersion": 2,
                        "capabilities": ["resume"], "maxChunk": 4194304, "maxConnections": 1},
                       separators=(",", ":")).encode()
    data = data_payload(3, 5 * 1048576, b"WaveLink")
    write("frames.json", {"header": ">IBBHI magic,version,type,flags,length", "vectors": [
        {"name": "PING", "type": 0x0F, "payloadHex": "", "frameHex": frame(0x0F, b"").hex()},
        {"name": "HELLO", "type": 0x01, "payloadHex": hello.hex(), "frameHex": frame(0x01, hello).hex()},
        {"name": "DATA file 3 offset 5 MiB 'WaveLink'", "type": 0x07, "fileIndex": 3, "offset": 5 * 1048576,
         "dataHex": b"WaveLink".hex(), "crc32c": crc32c(b"WaveLink"),
         "payloadHex": data.hex(), "frameHex": frame(0x07, data).hex()},
    ], "invalid": [
        {"why": "bad magic", "frameHex": "4145544902" + "0f" + "0000" + "00000000"},
        {"why": "version 1", "frameHex": "4145544801" + "0f" + "0000" + "00000000"},
        {"why": "length over 8 MiB", "frameHex": "4145544802" + "07" + "0000" + "00800001"},
    ]})

    fps = [hashlib.sha256(b"cert-a").digest(), hashlib.sha256(b"cert-b").digest(),
           bytes(32), bytes([0xFF]) * 32]
    write("sas.json", {"rule": "sha256('WaveLink-SAS-v1' || min(a,b) || max(a,b)), first 4 bytes BE mod 1e6",
                       "vectors": [
        {"a": fps[0].hex(), "b": fps[1].hex(), "code": sas(fps[0], fps[1])},
        {"a": fps[1].hex(), "b": fps[0].hex(), "code": sas(fps[1], fps[0])},
        {"a": fps[2].hex(), "b": fps[3].hex(), "code": sas(fps[2], fps[3])},
        {"a": fps[0].hex(), "b": fps[0].hex(), "code": sas(fps[0], fps[0])},
    ]})

    mib = 1048576
    size = 10 * mib + 123
    chunks = (size + mib - 1) // mib  # 11
    done = [0, 1, 2, 5, 10]
    missing = [[3 * mib, 5 * mib], [6 * mib, 10 * mib]]
    write("rangemap.json", {"vectors": [
        {"size": size, "chunkSize": mib, "chunks": chunks, "done": done, "bitmap": bitmap(done, chunks),
         "missing": missing},
        {"size": 0, "chunkSize": mib, "chunks": 0, "done": [], "bitmap": "", "missing": []},
        {"size": 3 * mib, "chunkSize": mib, "chunks": 3, "done": [], "bitmap": bitmap([], 3),
         "missing": [[0, 3 * mib]]},
        {"size": 3 * mib, "chunkSize": mib, "chunks": 3, "done": [0, 1, 2], "bitmap": bitmap([0, 1, 2], 3),
         "missing": []},
    ]})

    names = ["movie.mkv", "../../etc/passwd", "..\\..\\Windows\\x.dll", "a/b/c.txt", "..", ".", "",
             "  spaced.txt  ", "bad\u0000name\u001f.txt", "é" * 200, "/"]
    write("names.json", {"rule": "last path component after / or \\, drop control chars, trim spaces, "
                                 "'' . .. -> 'file', cap 255 UTF-8 bytes on a character boundary",
                         "vectors": [{"input": n, "output": sanitize(n)} for n in names]})


if __name__ == "__main__":
    main()

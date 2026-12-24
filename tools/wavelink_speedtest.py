#!/usr/bin/env python3
"""WaveLink speed test reference implementation (see protocol/speedtest.md).

Receiver:  python3 wavelink_speedtest.py serve
Sender:    python3 wavelink_speedtest.py send <receiver-ip> [seconds]

Works against the Mac and Android apps' Speed test mode, and between two
computers. Prints MB/s (10^6 bytes) and the 20 GB verdict. Logs no addresses.
"""
import os
import socket
import struct
import sys
import time

PORT = 52344
MAGIC = b"WLSPEED1"
GB20 = 20e9


def verdict(bytes_rx, micros):
    secs = micros / 1e6
    mbps = bytes_rx / secs / 1e6 if secs > 0 else 0.0
    if mbps <= 0:
        return mbps, float("inf"), "No data arrived. Target 20 min: FAIL."
    minutes = GB20 / (mbps * 1e6) / 60
    ok = "PASS" if minutes <= 20 else "FAIL"
    goal = "met" if minutes <= 10 else "not met"
    return mbps, minutes, (f"At this speed, 20 GB takes {minutes:.1f} minutes. "
                           f"Target 20 min: {ok}. (10 min goal: {goal}.)")


def recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        part = s.recv(n - len(buf))
        if not part:
            raise ConnectionError("closed early")
        buf += part
    return buf


def handle(conn):
    conn.settimeout(15)
    hdr = recv_exact(conn, 16)
    if hdr[:8] != MAGIC:
        return
    seconds, _flags = struct.unpack(">II", hdr[8:])
    if not 1 <= seconds <= 60:
        return
    conn.sendall(MAGIC)
    deadline = time.monotonic() + seconds + 10
    buf = bytearray(4 * 1024 * 1024)
    view = memoryview(buf)
    total = 0
    first = last = None
    while True:
        if time.monotonic() > deadline:
            return
        n = conn.recv_into(view)
        if n == 0:
            break
        now = time.monotonic()
        if first is None:
            first = now
        last = now
        total += n
    micros = int(((last or 0) - (first or 0)) * 1e6)
    conn.sendall(struct.pack(">QQ", total, micros))
    mbps, _, text = verdict(total, micros)
    print(f"received {total / 1e6:.0f} MB, {mbps:.1f} MB/s. {text}", flush=True)


def serve():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", PORT))
    srv.listen(1)
    print(f"speed test receiver listening on port {PORT}", flush=True)
    while True:
        conn, _ = srv.accept()
        with conn:
            try:
                handle(conn)
            except (OSError, ConnectionError) as e:
                print(f"test aborted: {type(e).__name__}")


def send(host, seconds=30):
    payload = os.urandom(1024 * 1024)
    with socket.create_connection((host, PORT), timeout=10) as s:
        s.sendall(MAGIC + struct.pack(">II", seconds, 0))
        if recv_exact(s, 8) != MAGIC:
            raise SystemExit("peer is not a WaveLink speed test receiver")
        s.settimeout(30)
        start = time.monotonic()
        end = start + seconds
        sent = 0
        next_print = start + 1
        while True:
            now = time.monotonic()
            if now >= end:
                break
            s.sendall(payload)
            sent += len(payload)
            if now >= next_print:
                print(f"  {now - start:4.0f}s  sent {sent / 1e6:8.0f} MB  "
                      f"({sent / (now - start) / 1e6:.1f} MB/s)")
                next_print += 1
        s.shutdown(socket.SHUT_WR)
        total, micros = struct.unpack(">QQ", recv_exact(s, 16))
    mbps, _, text = verdict(total, micros)
    print(f"receiver got {total / 1e6:.0f} MB in {micros / 1e6:.1f} s = {mbps:.1f} MB/s")
    print(text)


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "serve":
        serve()
    elif len(sys.argv) >= 3 and sys.argv[1] == "send":
        send(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 30)
    else:
        print(__doc__)
        sys.exit(2)

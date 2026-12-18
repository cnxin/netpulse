#!/usr/bin/env python3
"""
NetPulse Dual-End Benchmark Server v2 (zero-dependency, Python 3.8+)

Compatible with NetPulse v2.1.0+ mobile & desktop clients (TCP multi-stream / UDP / bi-dir).
Only serves controlled dual-end sessions; optionally requires a 6-digit pairing token.

Usage:
  python3 netpulse-bench.py --port 5209 --token 123456
  python3 netpulse-bench.py --host 0.0.0.0 --port 5209
"""

import argparse
import hmac
import json
import socket
import struct
import threading
import time

MAGIC = 0x4E504232  # "NPB2"
HEADER_FMT = "!IIHHIq"
HEADER_SIZE = struct.calcsize(HEADER_FMT)
FLAG_PUNCH = 0x0001


def session_hash(sid: str) -> int:
    h = 2166136261
    for b in sid.encode("utf-8"):
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


class UdpTracker:
    def __init__(self):
        self.received = 0
        self.bytes = 0
        self.ooo = 0
        self.dup = 0
        self.max_seq = 0
        self.recent = set()
        self.last_transit = None
        self.jitter_us = 0.0
        self.lock = threading.Lock()

    def record(self, seq: int, send_ts_us: int, recv_ts_us: int, size: int):
        if seq <= 0:
            return
        with self.lock:
            if seq in self.recent:
                self.dup += 1
                return
            self.recent.add(seq)
            if len(self.recent) > 8192:
                cutoff = max(0, self.max_seq - 4096)
                self.recent = {s for s in self.recent if s >= cutoff}
            self.received += 1
            self.bytes += size
            if seq < self.max_seq:
                self.ooo += 1
            else:
                self.max_seq = seq
            transit = recv_ts_us - send_ts_us
            if self.last_transit is not None:
                d = abs(transit - self.last_transit)
                self.jitter_us += (d - self.jitter_us) / 16.0
            self.last_transit = transit

    def snapshot(self):
        with self.lock:
            lost = max(0, self.max_seq - self.received) if self.max_seq > 0 else 0
            return self.bytes, self.received, lost, self.ooo, self.dup, round(self.jitter_us / 1000.0, 3)


class Session:
    def __init__(self, sid, proto, direction, block_bytes, target_mbps, pkt_bytes, ctrl_sock):
        self.id = sid
        self.hash = session_hash(sid)
        self.proto = proto
        self.direction = direction
        self.block_bytes = max(4096, min(1048576, block_bytes))
        self.target_mbps = max(0.1, min(10000.0, target_mbps))
        self.pkt_bytes = max(HEADER_SIZE, min(8972, pkt_bytes))
        self.ctrl = ctrl_sock
        self.t0 = time.monotonic()
        self.tcp_up = 0
        self.tcp_down = 0
        self.udp_down = 0
        self.udp_down_seq = 0
        self.udp_rx = UdpTracker()
        self.client_udp = None
        self.udp_sender_started = False
        self.closed = threading.Event()
        self.sec = 0
        self.lock = threading.Lock()
        self.data_socks = []

    def send_stats(self, final=False):
        if self.closed.is_set() and not final:
            return
        self.sec += 1
        ub, urx, ulost, uooo, udup, jitter = self.udp_rx.snapshot()
        with self.lock:
            up_b = ub if self.proto == "udp" else self.tcp_up
            dn_b = self.udp_down if self.proto == "udp" else self.tcp_down
        payload = {
            "op": "final" if final else "stats",
            "sec": self.sec,
            "upBytes": up_b,
            "downBytes": dn_b,
            "udpRx": urx,
            "udpLost": ulost,
            "udpOoo": uooo,
            "udpDup": udup,
            "jitterMs": jitter,
        }
        try:
            self.ctrl.sendall((json.dumps(payload) + "\n").encode("utf-8"))
        except OSError:
            pass

    def close(self):
        if self.closed.is_set():
            return
        self.closed.set()
        with self.lock:
            socks = list(self.data_socks)
            self.data_socks.clear()
        for s in socks:
            try:
                s.close()
            except OSError:
                pass
        try:
            self.ctrl.close()
        except OSError:
            pass


def main():
    ap = argparse.ArgumentParser(description="NetPulse Dual-End Benchmark Server v2")
    ap.add_argument("--host", default="::", help="Bind address (default: :: dual-stack, fallback 0.0.0.0)")
    ap.add_argument("--port", type=int, default=5209, help="TCP/UDP port (default: 5209)")
    ap.add_argument("--token", default="", help="Optional pairing token/code")
    args = ap.parse_args()

    sessions = {}
    sessions_by_hash = {}
    state_lock = threading.Lock()

    try:
        tcp = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        tcp.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        tcp.bind((args.host, args.port))
        udp = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
        udp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        udp.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        udp.bind((args.host, args.port))
        stack = "IPv4/IPv6 dual-stack"
    except OSError:
        bind4 = "0.0.0.0" if args.host == "::" else args.host
        tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        tcp.bind((bind4, args.port))
        udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        udp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        udp.bind((bind4, args.port))
        stack = "IPv4"

    tcp.listen(64)

    def remove_session(sess: Session):
        sess.close()
        with state_lock:
            if sessions.get(sess.id) is sess:
                del sessions[sess.id]
            if sessions_by_hash.get(sess.hash) is sess:
                del sessions_by_hash[sess.hash]

    def stats_loop(sess: Session):
        while not sess.closed.wait(1.0):
            sess.send_stats(final=False)

    def udp_send_loop(sess: Session, peer):
        bps = (sess.target_mbps * 1_000_000.0) / 8.0
        pad = b"\x00" * (sess.pkt_bytes - HEADER_SIZE)
        t0 = time.monotonic()
        sent = 0
        seq = 0
        while not sess.closed.is_set():
            allowed = (time.monotonic() - t0) * bps
            if sent + sess.pkt_bytes <= allowed:
                seq += 1
                ts_us = int((time.monotonic() - sess.t0) * 1_000_000)
                pkt = struct.pack(HEADER_FMT, MAGIC, sess.hash, 0, 0, seq, ts_us) + pad
                try:
                    n = udp.sendto(pkt, peer)
                except OSError:
                    break
                sent += n
                with sess.lock:
                    sess.udp_down += n
            else:
                time.sleep(0.001)

    def udp_recv_loop():
        while True:
            try:
                data, addr = udp.recvfrom(65535)
            except OSError:
                break
            if len(data) < HEADER_SIZE:
                continue
            magic, shash, _sid, flags, seq, send_ts = struct.unpack_from(HEADER_FMT, data, 0)
            if magic != MAGIC:
                continue
            with state_lock:
                sess = sessions_by_hash.get(shash)
            if sess is None or sess.closed.is_set() or sess.proto != "udp":
                continue
            if flags & FLAG_PUNCH:
                with sess.lock:
                    sess.client_udp = addr
                    start = sess.direction in ("down", "bidir") and not sess.udp_sender_started
                    if start:
                        sess.udp_sender_started = True
                if start:
                    threading.Thread(target=udp_send_loop, args=(sess, addr), daemon=True).start()
                continue
            if sess.direction in ("up", "bidir"):
                recv_ts = int((time.monotonic() - sess.t0) * 1_000_000)
                sess.udp_rx.record(seq, send_ts, recv_ts, len(data))

    threading.Thread(target=udp_recv_loop, daemon=True).start()

    def handle_tcp(conn: socket.socket, addr):
        ctrl_sess = None
        buf = b""
        try:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass
        try:
            while b"\n" not in buf and len(buf) < 4096:
                chunk = conn.recv(4096)
                if not chunk:
                    conn.close()
                    return
                buf += chunk
            line, rest = buf.split(b"\n", 1)
            msg = json.loads(line.decode("utf-8", errors="replace"))
            op = msg.get("op")
            if op == "hello":
                supplied = str(msg.get("token", ""))
                if args.token and not hmac.compare_digest(supplied, args.token):
                    conn.sendall(b'{"ok":false,"error":"\xe9\x85\x8d\xe5\xaf\xb9\xe7\xa0\x81\xe9\x94\x99\xe8\xaf\xaf"}\n')
                    conn.close()
                    return
                sid = str(msg.get("sessionId") or f"s_{time.time_ns()}")
                proto = "udp" if msg.get("proto") == "udp" else "tcp"
                direction = msg.get("dir") if msg.get("dir") in ("up", "down", "bidir") else "up"
                sess = Session(
                    sid=sid,
                    proto=proto,
                    direction=direction,
                    block_bytes=int(msg.get("blockBytes", 131072)),
                    target_mbps=float(msg.get("targetMbps", 50.0)),
                    pkt_bytes=int(msg.get("packetBytes", 1400)),
                    ctrl_sock=conn,
                )
                with state_lock:
                    old = sessions.get(sid)
                    sessions[sid] = sess
                    sessions_by_hash[sess.hash] = sess
                if old:
                    old.close()
                ctrl_sess = sess
                conn.sendall((json.dumps({"ok": True, "ver": 2, "udpPort": args.port, "server": "netpulse-py-2.1"}) + "\n").encode())
                print(f"[+] session {sid} from {addr[0]} ({proto.upper()} {direction})")
                threading.Thread(target=stats_loop, args=(sess,), daemon=True).start()
                while not sess.closed.is_set():
                    while b"\n" in rest:
                        ln, rest = rest.split(b"\n", 1)
                        try:
                            m2 = json.loads(ln.decode("utf-8", errors="replace"))
                            if m2.get("op") == "finish":
                                sess.send_stats(final=True)
                                time.sleep(0.05)
                                remove_session(sess)
                                return
                        except ValueError:
                            pass
                    chunk = conn.recv(1024)
                    if not chunk:
                        break
                    rest += chunk
                remove_session(sess)
            elif op == "data":
                sid = str(msg.get("sessionId", ""))
                with state_lock:
                    sess = sessions.get(sid)
                if sess is None or sess.closed.is_set():
                    conn.close()
                    return
                role = "down" if msg.get("role") == "down" else "up"
                with sess.lock:
                    sess.data_socks.append(conn)
                conn.sendall(b"OK\n")
                if role == "up":
                    if rest:
                        with sess.lock:
                            sess.tcp_up += len(rest)
                    while not sess.closed.is_set():
                        c = conn.recv(sess.block_bytes)
                        if not c:
                            break
                        with sess.lock:
                            sess.tcp_up += len(c)
                else:
                    payload = b"\x00" * sess.block_bytes
                    while not sess.closed.is_set():
                        conn.sendall(payload)
                        with sess.lock:
                            sess.tcp_down += len(payload)
            else:
                conn.close()
        except (OSError, ValueError):
            if ctrl_sess:
                remove_session(ctrl_sess)
            else:
                try:
                    conn.close()
                except OSError:
                    pass

    print(f"NetPulse Benchmark Server v2 listening on port {args.port} ({stack}, TCP/UDP)")
    print(f"Pairing token: {'(disabled)' if not args.token else args.token}")
    print("Press Ctrl+C to stop.")
    try:
        while True:
            conn, addr = tcp.accept()
            threading.Thread(target=handle_tcp, args=(conn, addr), daemon=True).start()
    except KeyboardInterrupt:
        print("\nStopping...")
    finally:
        tcp.close()
        udp.close()


if __name__ == "__main__":
    main()

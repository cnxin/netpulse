export interface PublicIperf3Node {
  label: string;
  host: string;
  port: number;
  region: string;
}

export const PUBLIC_IPERF3_NODES: PublicIperf3Node[] = [
  { label: '上海电信/多线 (iperf3.moji.fr / 备用)', host: 'iperf.he.net', port: 5201, region: 'HE.net 全球' },
  { label: '新加坡 (speedtest.singapore.linode.com)', host: 'speedtest.singapore.linode.com', port: 5201, region: '新加坡' },
  { label: '东京 (speedtest.tokyo2.linode.com)', host: 'speedtest.tokyo2.linode.com', port: 5201, region: '日本东京' },
  { label: '德国 (speedtest.wtnet.de)', host: 'speedtest.wtnet.de', port: 5200, region: '德国 10G' },
  { label: '法国 (ping.online.net)', host: 'ping.online.net', port: 5201, region: '法国' },
];

/**
 * Zero-dependency Python 3 server speaking the exact NetPulse v3 native wire protocol
 * (`NPBU` TCP upload, `NPBD` TCP download, `NPB2` UDP data, `NPBS` UDP jitter/loss query).
 */
export const NETPULSE_BENCH_PY_SCRIPT = `#!/usr/bin/env python3
"""NetPulse v3 Zero-Dependency Bench Server (Python 3.8+, stdlib only)."""
import argparse, hashlib, socket, struct, threading, time

MAGIC_UP, MAGIC_DN = b"NPBU", b"NPBD"
MAGIC_UDP, MAGIC_STAT = b"NPB2", b"NPBS"
CHUNK = 65536


def token_u64(token: str) -> int:
    clean = (token or "").strip()
    if not clean:
        return 0
    return struct.unpack(">Q", hashlib.sha256(clean.encode("utf-8")).digest()[:8])[0]


def handle_tcp(conn: socket.socket, expected_tok: int):
    try:
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        conn.settimeout(5.0)
        hdr = b""
        while len(hdr) < 16:
            part = conn.recv(16 - len(hdr))
            if not part:
                return
            hdr += part
        magic = hdr[:4]
        tok, dur_ms = struct.unpack(">QI", hdr[4:16])
        if expected_tok and tok != expected_tok:
            conn.sendall(b"AUTH")
            return
        dur_s = max(0.5, min(65.0, dur_ms / 1000.0))
        if magic == MAGIC_UP:
            conn.sendall(b"OKAY")
            conn.settimeout(3.0)
            deadline = time.monotonic() + dur_s + 4.0
            while time.monotonic() < deadline:
                if not conn.recv(CHUNK):
                    break
        elif magic == MAGIC_DN:
            conn.sendall(b"OKAY")
            payload = b"Z" * CHUNK
            deadline = time.monotonic() + dur_s
            while time.monotonic() < deadline:
                conn.sendall(payload)
    except OSError:
        pass
    finally:
        conn.close()


def run_udp(port: int, expected_tok: int):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("0.0.0.0", port))
    tracks = {}
    while True:
        data, peer = sock.recvfrom(4096)
        if len(data) < 24:
            continue
        magic = data[:4]
        sid, tok32 = struct.unpack(">QI", data[4:16])
        if expected_tok and tok32 != (expected_tok & 0xFFFFFFFF):
            continue
        if magic == MAGIC_UDP:
            seq, send_us = struct.unpack(">II", data[16:24])
            now_us = int(time.time() * 1_000_000) & 0xFFFFFFFF
            tr = tracks.setdefault(sid, {"rx": 0, "hi": 0, "ooo": 0, "bytes": 0, "last_d": None, "jit": 0.0})
            tr["rx"] += 1
            tr["bytes"] += len(data)
            if seq < tr["hi"]:
                tr["ooo"] += 1
            else:
                tr["hi"] = seq
            transit = (now_us - send_us) & 0xFFFFFFFF
            if transit > 0x7FFFFFFF:
                transit -= 0x100000000
            if tr["last_d"] is not None:
                diff = abs(transit - tr["last_d"])
                tr["jit"] += (diff - tr["jit"]) / 16.0
            tr["last_d"] = transit
        elif magic == MAGIC_STAT:
            tr = tracks.get(sid)
            if tr:
                resp = struct.pack(">4sQQQQ", MAGIC_STAT, tr["rx"], tr["ooo"], tr["bytes"], int(tr["jit"]))
                sock.sendto(resp, peer)


def main():
    ap = argparse.ArgumentParser(description="NetPulse v3 Native Bench Server")
    ap.add_argument("-p", "--port", type=int, default=5209)
    ap.add_argument("--token", default="")
    args = ap.parse_args()
    tok = token_u64(args.token)
    threading.Thread(target=run_udp, args=(args.port, tok), daemon=True).start()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.port))
    srv.listen(64)
    print(f"[NetPulse Bench] Listening TCP/UDP 0.0.0.0:{args.port} (auth={'on' if tok else 'off'})", flush=True)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle_tcp, args=(conn, tok), daemon=True).start()


if __name__ == "__main__":
    main()
`;

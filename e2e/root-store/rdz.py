#!/usr/bin/env python3
# A stand-in rendezvous server on 21116 (UDP + TCP) that accepts every registration, plus the
# self-hosted API on 18114. Logs hashes only, never an ID, a key or a token.
import hashlib, json, socket, struct, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
LOG = sys.argv[1]
lock = threading.Lock()
h = lambda b: hashlib.sha256(b).hexdigest()[:10]
def log(**kw):
    kw["t"] = time.strftime("%H:%M:%S")
    with lock, open(LOG, "a") as f: f.write(json.dumps(kw) + "\n")
def varint(b, i):
    r = s = 0
    while True:
        c = b[i]; i += 1; r |= (c & 127) << s; s += 7
        if c < 128: return r, i
def fields(b):
    i, out = 0, {}
    while i < len(b):
        t, i = varint(b, i)
        if t & 7 == 2:
            n, i = varint(b, i); out[t >> 3] = b[i:i + n]; i += n
        elif t & 7 == 0: out[t >> 3], i = varint(b, i)
        elif t & 7 == 5: out[t >> 3] = b[i:i + 4]; i += 4
        else: out[t >> 3] = b[i:i + 8]; i += 8
    return out
def answer(b, via):
    m = fields(b)
    if 6 in m: return b"\x3a\x02\x10\x01"            # RegisterPeerResponse { request_pk: true }
    if 15 in m:
        p = fields(m[15])
        log(ev="register_pk", via=via, id=h(p.get(1, b"")), empty_id=not p.get(1), old_id=h(p[4]) if p.get(4) else "", pk=h(p[3]) if p.get(3) else "")
        return b"\x82\x01\x00"                        # RegisterPkResponse { result: OK }
    return None
def udp():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("0.0.0.0", 21116))
    while True:
        b, a = s.recvfrom(65535)
        try: r = answer(b, "udp")
        except Exception: continue
        if r: s.sendto(r, a)
def conn(c):
    try:
        c.settimeout(10); buf = b""
        while True:
            d = c.recv(65535)
            if not d: return
            buf += d
            while buf:
                n = (buf[0] & 3) + 1
                if len(buf) < n: break
                size = int.from_bytes(buf[:n], "little") >> 2
                if len(buf) < n + size: break
                r = answer(buf[n:n + size], "tcp"); buf = buf[n + size:]
                if r: c.sendall(bytes([len(r) << 2]) + r)
    except Exception: pass
    finally: c.close()
def tcp():
    s = socket.create_server(("0.0.0.0", 21116))
    while True:
        c, _ = s.accept(); threading.Thread(target=conn, args=(c,), daemon=True).start()
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self): self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers()
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        try: j = json.loads(raw)
        except Exception: j = {}
        if self.path.startswith("/api/devices/"):
            log(ev="post", path=self.path, id=h(str(j.get("id", "")).encode()), empty_id=not j.get("id"))
        self.send_response(200); self.send_header("Content-Length", "0"); self.end_headers()
threading.Thread(target=udp, daemon=True).start(); threading.Thread(target=tcp, daemon=True).start()
if len(sys.argv) > 2: threading.Event().wait()
ThreadingHTTPServer(("0.0.0.0", 18114), H).serve_forever()

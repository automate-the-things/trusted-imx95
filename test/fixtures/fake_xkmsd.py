#!/usr/bin/env python3
"""A stand-in xkmsd for test/platform_image_xkmsd_test.sh and
test/platform_image_xkmsd_netface_test.sh: `init`, `-version`, and the daemon
(`--config FILE`) with a TLS REST listener, the passphrase barrier and the
SIGTERM lines of go-xkms v0.67.0-alpha. Every certificate is made by openssl
at run time; no key is a literal here.

The REST listener asks every client for a certificate and verifies one that
is given against the config's ca_file (the admin client CA that init writes);
an unverified certificate fails the handshake. Every route but /health then
needs a verified peer, else 401.

Environment:
  FAKE_INIT=fail         init exits 1 and writes nothing (as does every init
                         of a node that has its ca-bundle.pem already)
  FAKE_DAEMON            noready, serve-any, ignore-ro, rekey (one more line
                         in admin-key.pem at every start), sigterm-silent,
                         sigterm-nonzero, sigterm-die, sealed-shutdown,
                         sealed-text, shutdown-qualified, shutdown-json,
                         shutdown-json-qualified (see the term handler);
                         exit-early (the node logs 'Server shutdown complete'
                         at the unseal and exits 0 after its first ready
                         status answer, before any signal)
  FAKE_TLS               the server certificates. By default the sealed node
                         serves the bootstrap certificate init wrote
                         (unified-tls/cert.pem); the first unseal writes a
                         server CA (unified-tls/ca-bundle.pem) and the node
                         then serves a certificate that CA issued. no-bundle:
                         no bundle is written; keep-bootstrap: the node keeps
                         its bootstrap certificate; untrusted: the sealed node
                         serves a certificate init did not write;
                         hang-after-unseal: once unsealed (bundle written),
                         every connection is held open, unanswered, until
                         the client closes it
  FAKE_STATUS_SLOW=S     each ready /v1/barrier/status answer after the unseal
                         waits S seconds
  FAKE_UI                noui (default: /ui/ is an unknown route), console
                         (/ui/ serves a page), body (/ui/ is a 404 with a body
                         of its own), sealed (every unseal is refused: 503)
  FAKE_UNSEAL            open-at-start (the node starts unsealed and refuses
                         the unseal, 400), reject-open (the unseal answers 500
                         but opens the barrier), status-sealed (once unsealed,
                         /v1/barrier/status still reports sealed: true)
  FAKE_STATUS_DELAY=N    the first N GETs of /v1/barrier/status after the
                         unseal answer 503 (a server still provisioning)
  FAKE_STATUS_BODY=NAME  the ready /v1/barrier/status after the unseal answers
                         200 with the body NAME of STATUS_BODIES, "sealed"
                         false in it where it has one
  FAKE_SEALED_BODY=NAME  /v1/barrier/status before the unseal answers 200 with
                         the body NAME, "sealed" true in it, instead of 503
  FAKE_RECORD=DIR        the daemon writes its PID to DIR/daemon.pid, a copy
                         of its config to DIR/config.yaml, DIR/unseal.posted
                         when an unseal request reaches it, and DIR/conn.log
                         (see rec below)
  FAKE_PV, FAKE_REV      the version and the commit -version prints; both must
                         be set for -version
  FAKE_STAMP             -version with one field broken: wrongcommit,
                         shortcommit, nocommit, commitextra, wrongversion,
                         noversion, versionextra; pvonly prints 'xkmsd PV'
                         and nothing else
  FAKE_REFUSE            how a configuration with no default_backend is
                         refused: ca (the server CA bundle is missing), near
                         (other words), plain (the right words, not as JSON);
                         by default the right words as a JSON log line
"""
import base64
import json
import os
import re
import shutil
import signal
import socket
import ssl
import stat
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def selfsigned(cn, key, cert):
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                    "-nodes", "-days", "1", "-subj", "/CN=" + cn, "-addext", "subjectAltName=IP:127.0.0.1",
                    "-keyout", key, "-out", cert], check=True, capture_output=True)


if len(sys.argv) > 1 and sys.argv[1] == "init":
    # init: the SO PIN from the environment only; writes the server
    # certificate and, apart from it, the admin client certificate and the
    # client-CA bundle that trusts it.
    pin = os.environ.get("XKMS_SO_PIN", "")
    if not pin:
        print("stub: XKMS_SO_PIN is not set")
        sys.exit(1)
    if os.environ.get("FAKE_INIT") == "fail":
        print("stub: init failed")
        sys.exit(1)
    st = sys.argv[sys.argv.index("-data-dir") + 1]
    if os.path.exists(st + "/ca-bundle.pem"):
        # As xkmsd: a second init of a node is refused (status 1).
        print("stub: already initialised")
        sys.exit(1)
    os.makedirs(st + "/unified-tls", exist_ok=True)
    selfsigned("127.0.0.1", st + "/unified-tls/key.pem", st + "/unified-tls/cert.pem")
    selfsigned("xkms-admin", st + "/admin-key.pem", st + "/admin-cert.pem")
    shutil.copy(st + "/admin-cert.pem", st + "/ca-bundle.pem")
    with open(st + "/stub-pin", "w") as f:
        f.write(pin)
    print("initialization completed")
    sys.exit(0)
if "-version" in sys.argv:
    # The daemon's version block (Version and Git Commit fields). FAKE_STAMP
    # breaks one field: wrongcommit, shortcommit, nocommit, wrongversion,
    # noversion, versionextra, commitextra; pvonly prints the PV and nothing else.
    stamp = os.environ.get("FAKE_STAMP", "")
    pv, rev = os.environ["FAKE_PV"], os.environ["FAKE_REV"]
    if stamp == "pvonly":
        print("xkmsd " + pv)
        sys.exit(0)
    print("xkmsd - xKMS Daemon")
    if stamp == "wrongversion":
        print("  Version:    0.0.1-alpha")
    elif stamp == "versionextra":
        print("  Version:    " + pv + " (modified)")
    elif stamp != "noversion":
        print("  Version:    " + pv + "  ")
    if stamp == "wrongcommit":
        print("  Git Commit: " + "0" * 40)
    elif stamp == "shortcommit":
        print("  Git Commit: " + rev[:12])
    elif stamp == "commitextra":
        print("  Git Commit: " + rev + " dirty")
    elif stamp != "nocommit":
        print("  Git Commit: " + rev)
    print("  Built:      unknown")
    sys.exit(0)
conf = sys.argv[sys.argv.index("--config") + 1]
cfg = open(conf).read()
record = os.environ.get("FAKE_RECORD", "")
if record:
    with open(record + "/daemon.pid", "w") as f:
        f.write("%d\n" % os.getpid())
    shutil.copy(conf, record + "/config.yaml")
state = os.path.dirname(re.search(r'datastore:.*?path: "([^"]+)"', cfg, re.S).group(1))
sock = re.search(r'socket_path: "([^"]+)"', cfg).group(1)
mode = os.environ.get("FAKE_DAEMON", "")
if mode == "noready":
    print("stub: never ready")
    sys.exit(1)
def refuse_config(why):
    # v0.67.0-alpha's refusal of a configuration it cannot load (status 1).
    print(json.dumps({"level": "ERROR", "msg": "Failed to load configuration",
                      "error": "invalid configuration: " + why}), flush=True)
    sys.exit(1)


if mode != "serve-any":
    # As xkmsd: an enabled listener needs a port (the file's, or
    # XKMS_SERVER_REST_PORT / XKMS_SERVER_GRPC_PORT); then a key backend.
    for proto, name in (("rest", "REST"), ("grpc", "gRPC")):
        if re.search(r"^  %s: true" % proto, cfg, re.M) and not re.search(r"%s_port: \d+" % proto, cfg) \
                and not os.environ.get("XKMS_SERVER_%s_PORT" % proto.upper()):
            refuse_config("invalid %s port: 0" % name)
if mode != "serve-any" and not re.search(r"^default_backend:", cfg, re.M):
    # FAKE_REFUSE: the configuration with no key backend is refused for
    # another reason: ca (the server CA bundle is missing), near (other
    # words), plain (the right words, not as the JSON log line).
    refuse = os.environ.get("FAKE_REFUSE", "")
    if refuse == "ca":
        p = re.search(r'ca_file: "([^"]+)"', cfg).group(1)
        print(json.dumps({"level": "ERROR", "msg": "Failed to create server",
                          "error": "failed to initialize qrdb storage: failed to create embedded qrdb node: qrdb node: "
                                   "build unified server TLS config: failed to read %s: open %s: no such file or directory"
                                   % (p, p)}), flush=True)
        sys.exit(1)
    if refuse == "near":
        refuse_config("default_backend must be specified: no backends enabled")
    if refuse == "plain":
        print("invalid configuration: default_backend must be specified", flush=True)
        sys.exit(1)
    refuse_config("default_backend must be specified")
if not os.access(state, os.W_OK):
    if mode == "ignore-ro":
        sys.exit(0)
    print("stub: the state directory is read-only")
    sys.exit(1)
storage = re.search(r'datastore:.*?path: "([^"]+)"', cfg, re.S).group(1)
cafile_cfg = re.search(r'ca_file: "([^"]+)"', cfg)
if mode != "serve-any" and cafile_cfg and not os.path.exists(cafile_cfg.group(1)):
    # v0.67.0-alpha on a state init never wrote: the server CA bundle the
    # configuration names is missing, the daemon refuses to start.
    p = cafile_cfg.group(1)
    print(json.dumps({"level": "ERROR", "msg": "Failed to create server",
                      "error": "failed to initialize qrdb storage: failed to create embedded qrdb node: qrdb node: "
                               "build unified server TLS config: failed to read %s: open %s: no such file or directory"
                               % (p, p)}), flush=True)
    sys.exit(1)
if mode == "rekey":
    # A daemon that rewrites a key at every start (one more line in the
    # admin client key, which still loads).
    with open(storage + "/admin-key.pem", "a") as f:
        f.write("\n")
ui = os.environ.get("FAKE_UI", "noui")
unseal_mode = os.environ.get("FAKE_UNSEAL", "")
status_delay = [int(os.environ.get("FAKE_STATUS_DELAY", "0"))]
unsealed = [unseal_mode == "open-at-start"]
lock = threading.Lock()
tls_mode = os.environ.get("FAKE_TLS", "")
status_slow = float(os.environ.get("FAKE_STATUS_SLOW", "0"))
# Barrier status bodies: V is the state the body reports, W the other one,
# N the state as a number (each a word of its own: NaN is kept). Only "ok"
# is a status; each other one only looks like one to a text match or to a
# JSON reader that takes NaN and Infinity.
STATUS_BODIES = {
    "ok": '{"sealed": V, "initialized": true}',
    "truncated": '{"sealed": V',
    "string": '{"sealed": "V"}',
    "number": '{"sealed": N}',
    "nested": '{"barrier": {"sealed": V}}',
    "array": '[{"sealed": V}]',
    "invalid": '{"sealed": V,}',
    "dup": '{"sealed": W, "sealed": V}',
    "nan": '{"sealed": V, "progress": NaN}',
    "inf": '{"sealed": V, "progress": Infinity}',
    "neginf": '{"sealed": V, "progress": -Infinity}',
}
status_body_mode = os.environ.get("FAKE_STATUS_BODY", "")
sealed_body_mode = os.environ.get("FAKE_SEALED_BODY", "")


def status_body(name, sealed):
    v, w, n = ("true", "false", "1") if sealed else ("false", "true", "0")
    sub = {"V": v, "W": w, "N": n}
    return (re.sub(r"\b[VWN]\b", lambda m: sub[m.group(0)], STATUS_BODIES[name]) + "\n").encode()


tls_dir = storage + "/unified-tls"
serving = {}
rec_lock = threading.Lock()


def rec(line):
    # FAKE_RECORD/conn.log: one line per connection the REST listener
    # accepts ("accept TIME UNSEALED"), per held connection the client
    # closed ("close TIME") and per GET, when it arrives and before the peer
    # check ("get PATH UNSEALED"). A POST is not recorded here.
    if record:
        with rec_lock, open(record + "/conn.log", "a") as f:
            f.write(line + "\n")


def openssl(*args):
    subprocess.run(["openssl", *args], check=True, capture_output=True)


def server_ctx(cert, key):
    # Asks for a client certificate and verifies a given one against the
    # client CA (the config's ca_file); /health stays open without one, as on
    # the real node.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    cafile = re.search(r'ca_file: "([^"]+)"', cfg)
    if cafile and os.path.exists(cafile.group(1)):
        ctx.load_verify_locations(cafile.group(1))
        ctx.verify_mode = ssl.CERT_OPTIONAL
    return ctx


def transition():
    # The first unseal: a server CA, a certificate it issues for 127.0.0.1,
    # the CA as unified-tls/ca-bundle.pem, and the listener on that
    # certificate from the next connection on.
    d = state + "/stub-server-ca"
    os.makedirs(d, exist_ok=True)
    openssl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "1",
            "-subj", "/CN=xkms server CA", "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign", "-keyout", d + "/ca-key.pem", "-out", d + "/ca.pem")
    openssl("req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
            "-subj", "/CN=127.0.0.1", "-keyout", d + "/key.pem", "-out", d + "/req.pem")
    with open(d + "/ext", "w") as f:
        f.write("subjectAltName=IP:127.0.0.1\n")
    openssl("x509", "-req", "-in", d + "/req.pem", "-CA", d + "/ca.pem", "-CAkey", d + "/ca-key.pem",
            "-CAcreateserial", "-days", "1", "-extfile", d + "/ext", "-out", d + "/cert.pem")
    if tls_mode != "no-bundle":
        shutil.copy(d + "/ca.pem", tls_dir + "/ca-bundle.pem")
    if tls_mode != "keep-bootstrap":
        serving["ctx"] = server_ctx(d + "/cert.pem", d + "/key.pem")


class H(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def answer(self, code, body=b"", ctype="text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def verified(self):
        # A peer certificate is only returned once it verified against the
        # client CA: a request without one gets 401 on a protected route.
        if self.path == "/health" or self.connection.getpeercert():
            return True
        self.answer(401, b'{"error":"client certificate required"}\n', "application/json")
        return False

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if record and self.path == "/v1/barrier/unseal":
            open(record + "/unseal.posted", "w").close()
        if not self.verified():
            return
        if self.path != "/v1/barrier/unseal" or ui == "sealed":
            return self.answer(503, b'{"error":"SEALED"}\n', "application/json")
        if unsealed[0]:
            return self.answer(400, b'{"error":"already unsealed"}\n', "application/json")
        try:
            good = base64.b64decode(json.loads(data)["secret"]).decode() == open(storage + "/stub-pin").read()
        except Exception:
            good = False
        if not good:
            return self.answer(400, b'{"error":"bad secret"}\n', "application/json")
        unsealed[0] = True
        transition()
        if mode == "exit-early":
            print("Server shutdown complete", flush=True)
        if unseal_mode == "reject-open":
            return self.answer(500, b'{"error":"internal"}\n', "application/json")
        self.answer(204)

    def do_GET(self):
        rec("get %s %d" % (self.path, unsealed[0]))
        if not self.verified():
            return
        if not unsealed[0]:
            if sealed_body_mode and self.path == "/v1/barrier/status":
                return self.answer(200, status_body(sealed_body_mode, True), "application/json")
            return self.answer(503, b'{"error":"SEALED"}\n', "application/json")
        if self.path == "/health":
            return self.answer(200, b'{"status":"ok"}\n', "application/json")
        if self.path == "/v1/barrier/status":
            with lock:
                if status_delay[0] > 0:
                    status_delay[0] -= 1
                    return self.answer(503, b'{"error":"provisioning"}\n', "application/json")
            if unseal_mode == "status-sealed":
                return self.answer(200, b'{"sealed": true}\n', "application/json")
            time.sleep(status_slow)
            self.answer(200, status_body(status_body_mode or "ok", False), "application/json")
            if mode == "exit-early":
                # Gone before any stop: the shutdown line is already in the
                # log from the unseal, and the exit status is 0.
                self.wfile.flush()
                os._exit(0)
            return
        if self.path.startswith("/ui/") and ui == "console":
            return self.answer(200, b"<html><body>console</body></html>\n", "text/html")
        if self.path.startswith("/ui/") and ui == "body":
            return self.answer(404, b"the console is disabled\n")
        self.answer(404, b"404 page not found\n")


if re.search(r"^  rest: true", cfg, re.M) and os.path.exists(storage + "/unified-tls/cert.pem"):
    port = int(re.search(r"rest_port: (\d+)", cfg).group(1))

    def hold(conn):
        # A node that hangs: the connection stays open, unanswered, until
        # the client gives up on it.
        try:
            while conn.recv(4096):
                pass
        except OSError:
            pass
        rec("close %.3f" % time.time())
        conn.close()

    class TLSServer(ThreadingHTTPServer):
        # Each connection gets the certificate the node serves at that moment.
        def get_request(self):
            conn, addr = self.socket.accept()
            rec("accept %.3f %d" % (time.time(), unsealed[0]))
            if tls_mode == "hang-after-unseal" and unsealed[0]:
                threading.Thread(target=hold, args=(conn,), daemon=True).start()
                raise OSError("held")
            return serving["ctx"].wrap_socket(conn, server_side=True, do_handshake_on_connect=False), addr

        def handle_error(self, *_):
            pass

    srv = TLSServer(("127.0.0.1", port), H)
    if tls_mode == "untrusted":
        os.makedirs(state + "/stub-untrusted", exist_ok=True)
        selfsigned("127.0.0.1", state + "/stub-untrusted/key.pem", state + "/stub-untrusted/cert.pem")
        serving["ctx"] = server_ctx(state + "/stub-untrusted/cert.pem", state + "/stub-untrusted/key.pem")
    else:
        serving["ctx"] = server_ctx(tls_dir + "/cert.pem", tls_dir + "/key.pem")
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    print("REST server started addr=127.0.0.1:%d" % port, flush=True)
gport = re.search(r"grpc_port: (\d+)", cfg)
if re.search(r"^  grpc: true", cfg, re.M) and gport:
    print("gRPC server started addr=127.0.0.1:%s" % gport.group(1), flush=True)
s = socket.socket(socket.AF_UNIX)
# A second start on the same state finds the socket file of the first one
# (the fixture does not remove it on exit); xkmsd starts there again.
if os.path.exists(sock) and stat.S_ISSOCK(os.lstat(sock).st_mode):
    os.unlink(sock)
s.bind(sock)
s.listen(1)
SEALED = "Shutdown signal received before the server was up (sealed wait ended); exiting"


def term(*_):
    # v0.67.0-alpha: a sealed node logs the sealed-wait line, an unsealed one
    # 'Server shutdown complete'; both exit 0. sigterm-silent logs nothing;
    # sigterm-nonzero logs the right line and exits 1; sealed-shutdown logs
    # the unsealed line while sealed (the v0.64.2-alpha behaviour);
    # sealed-text logs other words for the sealed wait; exit-early ignores
    # the signal once unsealed (it exits by itself). Once unsealed,
    # shutdown-qualified adds " with errors" to the line; shutdown-json logs
    # it as a JSON line's msg, shutdown-json-qualified both.
    if mode == "exit-early" and unsealed[0]:
        return
    line = "Server shutdown complete" if unsealed[0] else SEALED
    if not unsealed[0] and mode == "sealed-shutdown":
        line = "Server shutdown complete"
    if not unsealed[0] and mode == "sealed-text":
        line = "Shutdown signal received while sealed; exiting"
    if unsealed[0] and mode in ("shutdown-qualified", "shutdown-json-qualified"):
        line += " with errors"
    if mode.startswith("shutdown-json"):
        line = json.dumps({"level": "INFO", "msg": line})
    if mode != "sigterm-silent":
        print(line, flush=True)
    os._exit(1 if mode == "sigterm-nonzero" else 0)


if mode != "sigterm-die":  # sigterm-die: no handler, the signal kills it (status 143)
    signal.signal(signal.SIGTERM, term)
print("Unix socket server started", flush=True)
while True:
    time.sleep(1)

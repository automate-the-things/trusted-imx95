#!/usr/bin/env python3
"""A fake xkmsd network face for test/xkms_burnin_netface_test.sh.

Two TLS listeners on 127.0.0.1 (random free ports, written to --ready as
"<rest> <grpc>"), both answering minimal HTTP/1.1. The client certificate is
optional at the TLS layer and checked per route: public routes answer 200,
any other route answers 200 with a client certificate signed by --ca and 401
without one; a certificate from another CA fails the handshake.

It counts concurrent connections; once --flood-at are open the flood is
"seen" and the mutant --mode acts:
  good      nothing changes
  open-key  /api/v1/keys (the list route only) answers 200 without a
            certificate (always)
  any-cert  also trusts --extra-ca once that file exists (the script's
            throwaway CA)
  restart   writes a new pid to <--state>/mainpid
  leak      creates 40 files in --fd-dir (descriptors that never close)
  wedge     every request answers 503 from then on
  odd       /api/v1/keys answers 404 without a certificate (always): neither
            a refusal nor an answer, so nothing is proven
  close-held      (always) a TLS connection that has sent fewer than 6 bytes
                  0.5 s after it is accepted is closed: the flood's
                  half-open connections are dropped
  grpc-refuse     (always) the gRPC listener is closed once the ready file
                  is written: every connection to it is refused
  grpc-open-flood the gRPC listener answers 200 without a certificate once
                  the flood is seen
  keys-open-flood the REST listener's key API (GET /api/v1/keys) answers 200
                  without a certificate once the flood is seen; every other
                  auth route, and the gRPC listener, stays refused

Test fixture only: certificates and keys are made by the test at run time.
"""

import argparse
import os
import socket
import ssl
import struct
import sys
import threading
import time


def drain(s):
    # half-close, then read until the client closes: a close with its data
    # unread would be a TCP reset that drops what was sent from its buffer
    try:
        s.shutdown(socket.SHUT_WR)
        s.settimeout(2)
        while s.recv(4096):
            pass
    except OSError:
        pass


PUBLIC = {
    "/health",
    "/health/live",
    "/health/ready",
    "/health/startup",
    "/api/v1/capabilities",
    "/api/v1/algorithms",
    "/v1/ca/bootstrap",
    "/ui/",
}
REASON = {200: "OK", 401: "Unauthorized", 404: "Not Found", 503: "Service Unavailable", 400: "Bad Request", 500: "Internal Server Error"}


class Fake:
    def __init__(self, args):
        self.args = args
        self.lock = threading.Lock()
        self.active = 0
        self.seen = threading.Event()
        self.extra_loaded = False
        self.ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH, cafile=args.ca)
        self.ctx.load_cert_chain(args.cert, args.key)
        self.ctx.verify_mode = ssl.CERT_OPTIONAL

    def flood_seen(self):
        self.seen.set()
        mode = self.args.mode
        if mode == "restart":
            path = os.path.join(self.args.state, "mainpid")
            with open(path) as f:
                pid = int(f.read().strip() or "0")
            with open(path + ".tmp", "w") as f:
                f.write("%d\n" % (pid + 1))
            os.replace(path + ".tmp", path)
        elif mode == "leak":
            for i in range(40):
                open(os.path.join(self.args.fd_dir, "leak-%d" % i), "w").close()

    def status(self, path, has_cert, idx=0):
        if self.args.mode == "wedge" and self.seen.is_set():
            return 503
        if self.args.mode == "grpc-open-flood" and idx == 1 and self.seen.is_set():
            return 200
        if path in PUBLIC:
            return 200
        if self.args.mode == "keys-open-flood" and idx == 0 and path == "/api/v1/keys" and self.seen.is_set():
            return 200
        if self.args.mode == "open-key" and path == "/api/v1/keys":
            return 200
        if self.args.mode == "odd" and path == "/api/v1/keys" and not has_cert:
            return 404
        return 200 if has_cert else 401

    def maybe_extra_ca(self):
        if self.args.mode != "any-cert" or self.extra_loaded or not self.args.extra_ca:
            return
        if os.path.exists(self.args.extra_ca):
            with self.lock:
                if not self.extra_loaded:
                    self.ctx.load_verify_locations(cafile=self.args.extra_ca)
                    self.extra_loaded = True

    def handle(self, raw, idx):
        with self.lock:
            self.active += 1
            first = self.active >= self.args.flood_at and not self.seen.is_set()
            if first:
                self.seen.set()
        if first:
            self.flood_seen()
        try:
            # longer than any flood of the test: a held half-open connection
            # stays open unless a mode drops it
            raw.settimeout(30)
            head1 = raw.recv(1, socket.MSG_PEEK)
            if not head1:
                return
            if self.args.mode == "close-held" and head1 == b"\x16":
                end = time.monotonic() + 0.5
                while len(raw.recv(16, socket.MSG_PEEK)) < 6 and time.monotonic() < end:
                    time.sleep(0.05)
                if len(raw.recv(16, socket.MSG_PEEK)) < 6:
                    return
            if head1 != b"\x16":
                # plain HTTP on the TLS port: Go's server answers 400;
                # plain-close answers nothing
                if self.args.mode != "plain-close":
                    raw.sendall(b"HTTP/1.0 400 Bad Request\r\n\r\nClient sent an HTTP request to an HTTPS server.\n")
                drain(raw)
                return
            self.maybe_extra_ca()
            try:
                conn = self.ctx.wrap_socket(raw, server_side=True, do_handshake_on_connect=False)
            except (OSError, ssl.SSLError):
                return
            try:
                conn.do_handshake()
            except (OSError, ssl.SSLError):
                # the alert is sent; close only after the client is done
                # sending, as a close with its request unread would be a TCP
                # reset that drops the alert from the client's receive buffer
                try:
                    with socket.socket(fileno=os.dup(conn.fileno())) as d:
                        drain(d)
                except OSError:
                    pass
                conn.close()
                return
            with conn:
                data = b""
                while b"\r\n\r\n" not in data and len(data) < 65536:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                line = data.split(b"\r\n", 1)[0].decode("latin-1").split()
                has_cert = conn.getpeercert(binary_form=True) is not None
                if self.args.mode in ("close", "reset") and not has_cert and len(line) >= 2:
                    if line[1].split("?", 1)[0] not in PUBLIC:
                        # accepted the request, then no answer: a close
                        # (empty reply) or a TCP reset, never a TLS alert
                        if self.args.mode == "reset":
                            conn.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                        return
                during = self.seen.is_set() and not has_cert and len(line) >= 2 and line[1].split("?", 1)[0] not in PUBLIC
                if during and self.args.mode == "flood-reset":
                    conn.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                    return
                if during and self.args.mode == "split-200" and b"\r\nuser-agent:" not in data.lower():
                    # an unauthenticated 200 to the flood loop's client (no
                    # User-Agent), its status line split across two TLS records
                    conn.sendall(b"HTTP/1.")
                    time.sleep(0.2)
                    conn.sendall(b"1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\n{}\n")
                    return
                if len(line) < 2:
                    code = 400
                elif during and self.args.mode == "flood-500":
                    code = 500
                else:
                    path = line[1].split("?", 1)[0]
                    code = self.status(path, conn.getpeercert(binary_form=True) is not None, idx)
                body = b"{}\n"
                head = "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % (
                    code,
                    REASON.get(code, "X"),
                    len(body),
                )
                conn.sendall(head.encode() + body)
        except (OSError, ssl.SSLError):
            pass
        finally:
            with self.lock:
                self.active -= 1
            raw.close()

    def serve(self, lsock, idx):
        while True:
            try:
                raw, _ = lsock.accept()
            except OSError:
                return
            threading.Thread(target=self.handle, args=(raw, idx), daemon=True).start()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--ca", required=True)
    p.add_argument("--cert", required=True)
    p.add_argument("--key", required=True)
    p.add_argument("--ready", required=True)
    p.add_argument("--mode", default="good", choices=["good", "open-key", "any-cert", "restart", "leak", "wedge", "odd", "close", "reset", "flood-500", "flood-reset", "split-200", "plain-close", "close-held", "grpc-refuse", "grpc-open-flood", "keys-open-flood"])
    p.add_argument("--flood-at", type=int, default=4)
    p.add_argument("--state", default=".")
    p.add_argument("--fd-dir", default="")
    p.add_argument("--extra-ca", default="")
    args = p.parse_args()
    fake = Fake(args)
    socks = []
    for _ in range(2):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", 0))
        s.listen(256)
        socks.append(s)
    with open(args.ready + ".tmp", "w") as f:
        f.write("%d %d\n" % (socks[0].getsockname()[1], socks[1].getsockname()[1]))
    os.replace(args.ready + ".tmp", args.ready)
    if args.mode == "grpc-refuse":
        socks[1].close()
        socks = socks[:1]
    threads = [threading.Thread(target=fake.serve, args=(s, i), daemon=True) for i, s in enumerate(socks)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return 0


if __name__ == "__main__":
    sys.exit(main())

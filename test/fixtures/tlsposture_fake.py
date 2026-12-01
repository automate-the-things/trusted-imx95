#!/usr/bin/env python3
"""A fake xkmsd TLS listener for test/xkms_burnin_tls_test.sh.

Listens on 127.0.0.1 on a free port (written to --port-file once bound),
completes TLS handshakes with the given certificate and settings and, when
--http is set, answers GET /ui/ with 200 and, with --headers, the three UI
security headers. Certificates and keys are made by the test at run time;
nothing here holds key material. Stopped by the test with SIGTERM to its PID.
"""
import argparse
import os
import select
import socket
import ssl
import struct
import threading
import time

VERSIONS = {
    "1.0": ssl.TLSVersion.TLSv1,
    "1.1": ssl.TLSVersion.TLSv1_1,
    "1.2": ssl.TLSVersion.TLSv1_2,
    "1.3": ssl.TLSVersion.TLSv1_3,
}


def answer(conn, headers):
    conn.settimeout(5)
    data = b""
    while b"\r\n\r\n" not in data and len(data) < 65536:
        chunk = conn.recv(4096)
        if not chunk:
            return
        data += chunk
    if data.startswith(b"GET /ui/ "):
        lines = ["HTTP/1.1 200 OK", "Content-Type: text/html", "Server: fakexkmsd/9.9.9"]
        if headers:
            lines += [
                "Strict-Transport-Security: max-age=63072000",
                "X-Content-Type-Options: nosniff",
                "Content-Security-Policy: frame-ancestors 'none'",
            ]
        body = b"<html><head><title>fake</title></head></html>"
    else:
        lines = ["HTTP/1.1 404 Not Found"]
        body = b""
    lines += ["Content-Length: %d" % len(body), "Connection: close"]
    conn.sendall(("\r\n".join(lines) + "\r\n\r\n").encode() + body)


def reneg_asked(conn):
    """After the handshake: True when the client's next record is a TLS
    handshake record (a renegotiation ClientHello), not application data or
    an alert. Peeks at the socket, so nothing is consumed."""
    ready, _, _ = select.select([conn], [], [], 10)
    if not ready:
        return False
    peek = socket.socket(fileno=os.dup(conn.fileno()))
    try:
        head = peek.recv(1, socket.MSG_PEEK)
    finally:
        peek.close()
    return head == b"\x16"


def serve_one(ctx, raw, args):
    try:
        raw.settimeout(10)
        with ctx.wrap_socket(raw, server_side=True) as conn:
            if args.on_reneg and reneg_asked(conn):
                if args.on_reneg == "stall":
                    # never answer the renegotiation request
                    time.sleep(30)
                else:
                    # a TCP reset, never an alert
                    conn.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                return
            if args.http:
                answer(conn, args.headers)
            else:
                # hold the connection open briefly so a client can finish
                conn.settimeout(3)
                try:
                    conn.recv(1)
                except (OSError, ssl.SSLError):
                    pass
    except (OSError, ssl.SSLError):
        pass
    finally:
        try:
            raw.close()
        except OSError:
            pass


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--cert", required=True)
    p.add_argument("--key", required=True)
    p.add_argument("--client-ca", default="")
    p.add_argument("--min", default="1.2", choices=sorted(VERSIONS))
    p.add_argument("--ciphers", default="ECDHE+AESGCM:ECDHE+CHACHA20")
    p.add_argument("--alpn", default="")
    p.add_argument("--http", action="store_true")
    p.add_argument("--headers", action="store_true")
    p.add_argument("--allow-reneg", action="store_true")
    # stall or reset once the client asks to renegotiate (an interrupted probe)
    p.add_argument("--on-reneg", default="", choices=["", "stall", "reset"])
    p.add_argument("--log", default="")
    p.add_argument("--reset-after", type=int, default=0)
    p.add_argument("--port-file", required=True)
    args = p.parse_args()

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = VERSIONS[args.min]
    ctx.set_ciphers(args.ciphers)
    ctx.load_cert_chain(args.cert, args.key)
    if args.client_ca:
        ctx.load_verify_locations(args.client_ca)
        ctx.verify_mode = ssl.CERT_REQUIRED
    if args.alpn:
        ctx.set_alpn_protocols(args.alpn.split(","))
    if args.allow_reneg:
        # SSL_OP_ALLOW_CLIENT_RENEGOTIATION: OpenSSL 3 refuses client-initiated
        # renegotiation unless this is set
        ctx.options |= 1 << 8

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(32)
    tmp = args.port_file + ".tmp"
    with open(tmp, "w") as f:
        f.write("%d\n" % srv.getsockname()[1])
    os.rename(tmp, args.port_file)
    accepted = 0
    while True:
        raw, _ = srv.accept()
        accepted += 1
        if args.reset_after and accepted > args.reset_after:
            # an interrupted probe: a TCP reset before any TLS, never an alert
            raw.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            raw.close()
            continue
        if args.log:
            with open(args.log, "a") as f:
                f.write("accept\n")
        threading.Thread(target=serve_one, args=(ctx, raw, args), daemon=True).start()


if __name__ == "__main__":
    main()

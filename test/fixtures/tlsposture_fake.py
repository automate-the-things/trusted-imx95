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


def answer(conn, headers, status="404 Not Found"):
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
        lines = ["HTTP/1.1 " + status]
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


# --tls12-default alert modes: the TLS alert description each one sends
ALERTS = {"alert-hf": 40, "alert-pv": 70}


def default_tls12_hello(raw, any_suites=False):
    """True for a ClientHello that offers TLS 1.2 only with the default suites.

    That is the shape of `s_client -tls1_2` with no -cipher: legacy version
    0x0303, no supported_versions extension, and more suites than the one a
    -cipher probe names plus the renegotiation SCSV. With any_suites, every
    TLS 1.2-only ClientHello matches.
    """
    data = b""
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        try:
            data = raw.recv(16384, socket.MSG_PEEK)
        except OSError:
            return False
        if len(data) >= 5 and len(data) >= 5 + int.from_bytes(data[3:5], "big"):
            break
        time.sleep(0.05)
    if len(data) < 5 + 4 + 2 + 32 + 1 or data[0] != 0x16 or data[5] != 1:
        return False
    body = data[9:5 + int.from_bytes(data[3:5], "big")]
    try:
        if body[0:2] != b"\x03\x03":
            return False
        i = 2 + 32
        i += 1 + body[i]
        nsuites = int.from_bytes(body[i:i + 2], "big") // 2
        i += 2 + nsuites * 2
        i += 1 + body[i]
        end = i + 2 + int.from_bytes(body[i:i + 2], "big")
        i += 2
        while i + 4 <= end:
            if body[i:i + 2] == b"\x00\x2b":
                return False
            i += 4 + int.from_bytes(body[i + 2:i + 4], "big")
    except IndexError:
        return False
    return any_suites or nsuites > 2


def serve_one(ctx, raw, args):
    try:
        raw.settimeout(10)
        if args.tls12_default and default_tls12_hello(raw, args.tls12_default != "stall" and args.tls12_default != "reset"):
            if args.tls12_default in ALERTS:
                # refuse before any ServerHello: a fatal alert, then drain
                try:
                    raw.recv(16384)
                    raw.sendall(bytes([0x15, 3, 3, 0, 2, 2, ALERTS[args.tls12_default]]))
                    raw.shutdown(socket.SHUT_WR)
                    raw.settimeout(2)
                    while raw.recv(4096):
                        pass
                except OSError:
                    pass
            elif args.tls12_default == "stall":
                # never answer the default TLS 1.2 probe
                time.sleep(30)
            else:
                # a TCP reset, never an alert
                raw.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            return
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
                answer(conn, args.headers, args.status)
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
    # the highest protocol (empty: TLS 1.3); a TLS 1.3-only hello then gets
    # OpenSSL's protocol_version alert
    p.add_argument("--max", default="", choices=[""] + sorted(VERSIONS))
    p.add_argument("--ciphers", default="ECDHE+AESGCM:ECDHE+CHACHA20")
    p.add_argument("--alpn", default="")
    p.add_argument("--http", action="store_true")
    p.add_argument("--headers", action="store_true")
    p.add_argument("--allow-reneg", action="store_true")
    # stall or reset once the client asks to renegotiate (an interrupted probe)
    p.add_argument("--on-reneg", default="", choices=["", "stall", "reset"])
    # stall or reset only the default-suite TLS 1.2 handshake (the baseline
    # TLS 1.2 probe); a probe that names one suite still negotiates.
    # reset-any resets every TLS 1.2-only handshake; alert-hf and alert-pv
    # answer every TLS 1.2-only ClientHello with a fatal handshake_failure or
    # protocol_version alert, before any ServerHello.
    p.add_argument("--tls12-default", default="", choices=["", "stall", "reset", "reset-any"] + sorted(ALERTS))
    # the answer to any request but GET /ui/
    p.add_argument("--status", default="404 Not Found")
    # no session tickets (TLS 1.3 or 1.2): only an HTTP answer can follow the
    # handshake
    p.add_argument("--no-tickets", action="store_true")
    # select TLS compression when the client offers it (OpenSSL allows it
    # only at security level 1 or lower)
    p.add_argument("--compression", action="store_true")
    p.add_argument("--log", default="")
    p.add_argument("--reset-after", type=int, default=0)
    p.add_argument("--port-file", required=True)
    # listen on this port (0: a free one); a restarted fake keeps its port
    p.add_argument("--port", type=int, default=0)
    args = p.parse_args()

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = VERSIONS[args.min]
    if args.max:
        ctx.maximum_version = VERSIONS[args.max]
    ctx.set_ciphers(args.ciphers + (":@SECLEVEL=0" if args.compression else ""))
    if args.compression:
        ctx.options &= ~ssl.OP_NO_COMPRESSION
    if args.no_tickets:
        ctx.num_tickets = 0
        ctx.options |= ssl.OP_NO_TICKET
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
    srv.bind(("127.0.0.1", args.port))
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

# xkmsd burn-in and data-loss tests

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

Scripts in `scripts/xkms/burnin/`. Every option, default and exit code is in
[cli.md](cli.md#burn-in). Each test script takes the board's ssh target (root,
key auth) and drives xkmsd through `xkmsctl`; each has `--help` and
`--dry-run` (prints the plan, touches nothing). They share these options:
`--server <url>`, `--ctl <path>`, `--ctl-args "<..>"` (transport and TLS
files), `--work <dir>`, `--unseal-file <file>`, or the environment
`XKMS_SERVER`, `XKMS_CTL`, `XKMS_CTL_ARGS`, `XKMS_WORK`, `XKMS_BOARD`,
`XKMS_UNSEAL_FILE`. `XKMS_READY_WAIT` (seconds, default 120) is how long a
restart may take before xkmsd must answer again.

Needs: `xkmsctl` (from the build dir; the linux/arm64 one is for the board, run
a host build of go-xkms's `xkmsctl` on the machine that runs the scripts),
`ssh` to the board as root, and a reachable xkmsd. `netface.sh` also needs
`curl`, `openssl` and `python3`; `tlsposture.sh` needs only `curl` and
`openssl`.

Output is one line per check (`PASS` or `FAIL`), `CRITICAL:` for each
acknowledged write that is lost or changed, and a final
`SUMMARY <name>: PASS|FAIL checks=<n> failed=<n> critical=<n>`. Exit status 0
PASS, 1 FAIL or any CRITICAL, 2 usage, 130 when a script with background writers,
`functional.sh` or `soak.sh` is interrupted, when `netface.sh` gets INT or TERM,
or when `suite.sh` gets INT.
`powerloss.sh` without `--hard-reboot` prints `SUMMARY powerloss: SKIP (not
armed)` and exits 0.
Test keys have ids `bi-*` and stay on the server, except those the tests delete:
the keys of `functional.sh`, the throwaway keys of `soak.sh` and the shared ids
of `concurrency.sh`. An interrupted `soak.sh` can leave a throwaway key on the
server, and `functional.sh` names in a last `clean-up:` line what it left or
could not delete there. The work directory holds ledgers (ids, hashes, ciphertexts, signatures)
and test certificates. The scripts also make **private test keys** there, and
remove them. A `kill -9`, a power cut or an interruption while a key is being
made can leave one. Keep the directory private and delete it after the run. It
never holds xkmsd's own credentials.

A write counts as acknowledged only when xkmsctl returned success. The ledger
records the key id at once, before any follow-up call, then an artefact made
by the key and a fingerprint of its metadata; a follow-up that fails never
drops the id. Verification checks that every acknowledged id exists, decrypts
the old ciphertext, verifies the old signature, and compares the fingerprint
and any certificate.

Background writers (`restart-load.sh`, `powerloss.sh`) look at a stop flag only
between keys (a create and the calls that prove it). To stop them the script
sets the flag and waits for each to finish the key it is on, so a create xkmsctl
acknowledged is in the ledger before the verify. A writer still running after three xkmsctl timeouts plus
10 s (`BI_DRAIN_SECS`) is killed with its whole process group, its xkmsctl
included; when the script itself is interrupted, the writers are killed at once.
Each create of a writer or of a key set is noted as tried before it is sent; one
never acknowledged (failed, or cut off) is reported as unknown and never counted
lost. An interrupted `soak.sh` lets each client finish its current round of a few
requests, and kills a client still running after 10 s. The throwaway keys of
`soak.sh` are not noted.

A restart counts only when it is proven: every systemctl step must succeed, a
graceful or `kill -9` restart must change xkmsd's MainPID, and a hard reboot
must change the board's `/proc/sys/kernel/random/boot_id`.

### Unsealing after a restart

Every xkmsd start re-seals its barrier, and a sealed xkmsd refuses key
operations, so without an unseal every check after a restart would fail. With
`--unseal-file <file>` (or `XKMS_UNSEAL_FILE`) each proven restart is followed
by `xkmsd-deploy.sh --unseal-only --unseal-file <file> <board>`: no stop,
install or backup, only the barrier status and the unseal with the board's own
`curl` (as in README.md). A restart whose unseal fails is a failed restart. The file
is the deploy's unseal file (a regular file, mode 600, owned by you,
passphrase on the first line); it is checked before any board
contact, and a refused file exits 2. The passphrase goes only to the
deploy's ssh stdin, never into an argument, log or the work directory.

Without the file a restart that leaves xkmsd sealed fails with
`xkmsd is sealed after the <mode> restart: pass --unseal-file`. Creates a
writer sends while xkmsd is sealed are refused, never acknowledged, so they
count as unknown, never lost.

| Script | Proves | Fails when |
| --- | --- | --- |
| `functional.sh` | these `xkmsctl` key and certificate operations work against the live daemon (create, get, list, sign/verify, encrypt/decrypt, copy, export, rotate, delete, certificates). An optional feature the daemon does not offer (algorithms, backend list, status, CA bundle, CRL) and an RSA decryption its padding policy refuses are skipped and counted as PASS | an operation errors, or one that must be refused is accepted (a signature over another payload, a changed AES tag, export of a non-exportable key, `key get` of a missing or deleted key). The export is asked for an asymmetric and for a symmetric key, both made without the flag; for the symmetric one only `not exportable` is a refusal. For the export and the `key get` only the server's own refusal counts: a timeout, a lost connection or another error fails, and so does a refused export that leaves a file. A timeout, a lost connection or a login error also fails the signature, the tag and the optional-feature checks. The left file is found only with an `xkmsctl` that runs on this host: `board-ctl.sh` removes its board directory after a failed command and downloads nothing |
| `soak.sh` | a steady mixed load for hours: latency p50/p95/p99, error rate, daemon RSS and descriptor growth | error rate over `--max-error-pct` (at most two decimals; any other value is a usage error), RSS growth over `--max-rss-growth-pct`, descriptor growth over `--max-fd-growth`, a daemon restart, a lost key, a refused write of the key set, no calls made, an xkmsd that does not answer or whose PID cannot be read (before the start, the soak then does not begin), fewer than two board samples, or a first or last sample without a memory size or a descriptor count (a sample that could not be taken is one) |
| `durability.sh` | acknowledged writes survive a graceful restart and two `kill -9` | any ledger entry lost or changed (CRITICAL), a refused write, or a restart that is not proven or does not recover |
| `powerloss.sh` | acknowledged writes survive `echo b > /proc/sysrq-trigger` (no sync). Off unless `--hard-reboot`. Does not test the eMMC's own write cache | any acknowledged write lost (CRITICAL), no write acknowledged, or a board or xkmsd that does not come back |
| `diskfull.sh` | a filler leaves xkmsd `--margin-kib` (covering the blocks reserved for root when xkmsd runs as root; both reported), then writes go on until xkmsd reports no space; writes are acknowledged or refused promptly, xkmsd stays up, nothing acknowledged is lost, writes work again once the filler is removed, and after a graceful restart nothing acknowledged is lost | no no-space error within `--max-writes` writes or `--max-kib` KiB (the disk was never seen full), a hang, a crash, a loss, or no recovery (after the filler is removed or after the restart). The filler `.burnin-filler` is removed on exit |
| `concurrency.sh` | parallel clients racing on one key id: at most one create wins, concurrent signatures verify, delete leaves the key gone, unique-id writes all survive | two creates acknowledged, a failed or bad signature (each client needs one verified signature), the shared key missing after the create race or still there after the deletes, no delete acknowledged, an acknowledged create without a key-bound proof, a lost write, or xkmsd not active |
| `restart-load.sh` | restarts and `kill -9` while writers run: xkmsd comes back each time and no acknowledged write is lost | a restart that does not recover, no write acknowledged, or any loss (CRITICAL) |
| `netface.sh` | what the network reaches, read-only: xkmsd's listeners (ss, netstat or `/proc`; other daemons and bind addresses are INFO), every REST route with no client certificate and with one from a throwaway CA made at run time, plain HTTP, gRPC `key list` the same two ways, then a bounded flood (`--flood-conns`, at most 1024, held half-open plus a no-certificate handshake loop) and a settle | xkmsd owns a listener beyond TCP `--rest-port`/`--grpc-port` or none on `--rest-port` (a missing gRPC listener is not judged here), a listener has no owner in the listing, or no listener could be read; an authenticated route or plain HTTP answers 2xx without a valid certificate; gRPC succeeds without one; nothing is proven (an authenticated route answers other than 2xx or 401/403, a route gives no HTTP status and no client-certificate alert, plain HTTP gets no status, gRPC fails without an authentication refusal, a port no longer holds all `--flood-conns` connections after the during-flood probes, a handshake loop request ends without a refusal); after the settle MainPID changed (CRITICAL), the unit is not active, the authenticated `key list` fails (it must also succeed before the flood; during the flood its result is only INFO), descriptors grew over `--max-fd-growth` or could not be counted, or any unauthenticated request succeeded. With `board-ctl.sh` the gRPC part and the flood's unauthenticated gRPC probe are `SKIP` (needs a host `xkmsctl`), never a PASS. With `--addr` every probe connects to that address and keeps the host name of `--server` (else of the ssh target) for SNI and verification. A host `xkmsctl` then reaches `--addr` through a local CONNECT relay (python3, on this host's loopback, only for the REST, gRPC and `--server` ports): the unauthenticated gRPC probes use it when `--addr` is not that host, and the flood's authenticated `key list` uses it unless `--server` is a URL of the `--addr` host. A call the relay did not carry FAILs; with `board-ctl.sh` the authenticated `key list` FAILs unless `--server` is such a URL. Proxy variables in the environment are ignored |
| `tlsposture.sh` | how the REST (8443) and gRPC (9443) ports set up TLS, from this host with `openssl s_client` and `curl` only (no ssh, needs no `xkmsctl`): TLS 1.0 and 1.1 refused; TLS 1.2 suites from a fixed list; the server certificate chains to `--tls-ca`, has an EC ≥ 256 key on P-256, P-384 or P-521, an RSA ≥ 2048 key, or an Ed25519 or Ed448 key, is signed with a known strong algorithm (RSA-PSS judged by its hash and MGF1 hash, not its name; so is every intermediate the server sends; a self-issued one is INFO), more than `--min-days` (30) left and a SAN covering `--addr`; compression off. TLS 1.2/1.3, the accepted suites, ALPN `h2` on gRPC and the UI's security headers (HSTS, nosniff, frame restriction, a versioned `Server`) are INFO only. A check the host's openssl cannot make (it cannot offer TLS 1.0/1.1, or a listed suite) is a `SKIP`, named in the SUMMARY, never a PASS. Two others FAIL as inconclusive: an openssl that cannot offer TLS compression (one without zlib), and one whose `s_client` cannot leave out its default CA certificates (`-no-CAfile`, `-no-CApath`, `-no-CAstore`). Complements `netface.sh`, which covers client certificates and unauthenticated routes | no TLS handshake on a port, TLS 1.0 or 1.1 or a forbidden suite not shown refused (a timeout or a reset, for example), TLS 1.0 or 1.1 accepted, a CBC, RSA key exchange, 3DES, RC4, NULL, EXPORT or anonymous suite accepted under TLS 1.2, a certificate that does not chain, has a weak key or an EC key on another or no named curve, a leaf or intermediate signed with SHA-1/MD5 (an RSA-PSS hash or MGF1 hash included) or an algorithm or PSS parameters that cannot be read, expires within `--min-days` or whose SAN misses the address, a certificate on `GET /ui/` that does not verify or a `curl` that cannot be confined to `--tls-ca`, compression on, or a client-initiated TLS 1.2 renegotiation the server does not refuse with an alert (a timeout, reset or end of the connection is inconclusive and fails too) |

## Running

`powerloss.sh --hard-reboot` reboots the board without a sync, so other unsaved
data on the board can be lost.

    scripts/xkms/burnin/functional.sh --ctl-args "<transport/TLS>" <board>
    scripts/xkms/burnin/durability.sh --unseal-file <file> <board>
    scripts/xkms/burnin/soak.sh --hours 8 <board>
    scripts/xkms/burnin/powerloss.sh --hard-reboot --unseal-file <file> <board>
    scripts/xkms/burnin/netface.sh --tls-ca <ca.pem> --ctl-args "<transport/TLS>" <board>
    scripts/xkms/burnin/tlsposture.sh --addr <board address> --tls-ca <board CA bundle> \
        --tls-cert <client cert> --tls-key <client key>

`netface.sh` reads its routes from `--routes <file>` (`METHOD PATH auth|public`
per line) or from the list in the script, taken from go-xkms `faf449e` plus `/v1/barrier/*` from the deploy script. If that list falls
behind go-xkms, `--routes` with `GET /v1/barrier/status`, `GET /api/v1/keys` and
`POST /api/v1/keys/{id}/sign` (all `auth`) is the minimum to probe.

`tlsposture.sh` takes the address, not the ssh target (default: the host of
`--server`), and the TLS files from its own options or from `--tls-ca`,
`--tls-cert` and `--tls-key` in `--ctl-args`. The client certificate goes
with every handshake and with `GET /ui/`. A server that requires one ends a
handshake with the same alert it uses to refuse a suite, so that alert counts
as a refusal only when the server is shown to accept the certificate given.
The board's admin key stays on the board (see Board client
below), so give a client credential the board accepts that may live on this
host, or none: without one the handshake checks still run, but a suite refused
with a handshake-failure alert is inconclusive and FAILs, the renegotiation
check FAILs when the server ends the session first, and the UI header check is
a `SKIP`.

### The whole suite

`scripts/xkms/burnin/suite.sh` runs, in order, `functional.sh`,
`concurrency.sh`, `durability.sh`, `restart-load.sh` and `soak.sh --hours
<--soak-hours>` (default 1); with `--destructive` it then runs `diskfull.sh`
and, last, `powerloss.sh --hard-reboot`. Each gets the common options, the
unseal file included, and its own work directory `<work>/<script>`; its output
is kept in `<work>/<script>.log`. Give each run a new work directory:
`functional.sh` does not start (exit 2) when the certificates of an earlier run
are in its directory. The suite stops after the first script that
prints a CRITICAL line and carries on after a plain FAIL. It prints
`SUMMARY suite: PASS|FAIL|CRITICAL` and exits 0 only on PASS. `--dry-run`
prints the plan and contacts nothing. The suite does not run `netface.sh` or
`tlsposture.sh`; run them on their own. Ctrl-C ends the suite once the
running script has ended: no further script starts and no `SUMMARY suite` line is
printed.

The run record `<work>/suite-record.txt` has one `name: value` line each:

    suite: xkmsd burn-in
    start: <UTC time>
    xkmsd-version: <a line of the board's xkmsd --version>   (up to 10)
    go-xkms-commit: <its Git Commit, or unknown>
    <script>: exit <n>; <the script's SUMMARY line, or "no SUMMARY line">
    soak-start: <UTC time>
    soak-end: <UTC time>
    <script>: CRITICAL: the suite stops here
    <script>: not run (stopped after the CRITICAL in <script>)
    diskfull: not run (no --destructive)
    powerloss: not run (no --destructive)
    end: <UTC time>
    verdict: PASS|FAIL|CRITICAL

When a script's log cannot be saved, the suite stops, and the record ends with
`<script>: exit <n>; its log could not be saved: the suite stops here`.

It never holds the board's address or ssh target, key material, the
passphrase or the unseal file's path.

Check a record on this host with `scripts/xkms/burnin/record-check.sh`, or:

    make xkms-board-record-check XB_RECORD=<work>/suite-record.txt XB_SOAK_HOURS=8

Only the record of a `--destructive` run can pass; see
[cli.md](cli.md#record-checksh).

The board run:

    XKMS_BOARD=<board> scripts/xkms/burnin/suite.sh \
        --ctl scripts/xkms/burnin/board-ctl.sh --server /run/xkms/xkms.sock \
        --unseal-file <passphrase file> --soak-hours 8 --destructive <board>

(`--server /run/xkms/xkms.sock` is the socket route of Board client below.)

### Board client

xkmsd needs mutual TLS on every transport, and its only client credential is
the init admin credential in its storage directory, readable by the `xkms`
user alone. The key must not leave the board, so the suite runs the board's own
`xkmsctl` through `scripts/xkms/burnin/board-ctl.sh`, which runs it over ssh as
the `xkms` user and names the key by path only:

    XKMS_BOARD=<board> scripts/xkms/burnin/functional.sh \
        --ctl scripts/xkms/burnin/board-ctl.sh --server /run/xkms/xkms.sock <board>

The board's `xkmsctl` talks to xkmsd over its unix socket,
`/run/xkms/xkms.sock`, given with `--server` and no `--transport rest`. The
https route does not work from the board itself when xkmsd's REST (8443) and
gRPC (9443) listeners are bound to the board's network address only: the
name in xkmsd's TLS certificate resolves to loopback on the board, where
nothing listens, and without `--server` `xkmsctl` calls `http://localhost:8443`
and the connection is refused. The suite passes `--server` unchanged to every
script and `board-ctl.sh` passes it unchanged to the board's `xkmsctl`. Over
the socket `key decrypt` prints the plaintext base64-encoded; the scripts take
exactly the plaintext or exactly its base64 as the plaintext, nothing else.

Set `XKMS_BOARD` to the same target as the positional `<board>`. It adds
`--tls-ca`, `--tls-cert` and `--tls-key` from `XKMS_BOARD_TLS_CA`,
`XKMS_BOARD_TLS_CERT` and `XKMS_BOARD_TLS_KEY` (defaults under
`/var/lib/xkms/storage`: `unified-tls/ca-bundle.pem` as the CA, `admin-cert.pem`,
`admin-key.pem`); `XKMS_BOARD_CTL` is the board's `xkmsctl`. Files named by
`--output`, `--key-output`, `--ca-cert`, `--ca-key`, `--csr`, `cert save` and
`key export` move through a per-call temp directory on the board, removed on
exit. The script header has the details.

Run `powerloss.sh` and `diskfull.sh` last on a board you can reach again:
the first reboots it, the second fills `/var/lib/xkms` for a short time.
None of the scripts touches fuses, the life cycle or RPMB.

## Status

The scripts' `--help` and `--dry-run` are tested
(`test/xkms_board_tools_burnin_test.sh`). The unseal after each restart is tested
against a fake board that re-seals on every start
(`test/xkms_board_tools_unseal_test.sh`), `suite.sh` and its record with stub
scripts (`test/xkms_board_tools_suite_test.sh`), and `record-check.sh` on
made-up records (`test/xkms_burnin_record_test.sh`).
The removal of the private test keys and an interrupted `functional.sh`,
`soak.sh` or `suite.sh` are tested against that fake board too
(`test/xkms_board_tools_burnin_keys_test.sh`).
`functional.sh` has run against a local embedded keystore. `netface.sh` is
tested against a local fake xkmsd (`test/xkms_burnin_netface_test.sh`) and
`tlsposture.sh` against local TLS fakes and mutants
(`test/xkms_burnin_tls_test.sh`). `make platform-image-xkmsd-netface` runs both
against the xkmsd the platform image pins, on the build host's loopback
address.

Not confirmed on the board: the suite, `netface.sh` and `tlsposture.sh` have not
run there.

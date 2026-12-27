#!/usr/bin/env bash
# scripts/platform-image-rootfs-audit.py: the offline audit of a built rootfs
# archive. Every fixture archive is built here, at run time, in the temp dir,
# by python3 tarfile with modes and owners set in the TarInfo (no root, nothing
# committed); the private key is generated with openssl genpkey. A clean
# production rootfs passes, and one mutant per check fails it.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

AUD="$ROOT/scripts/platform-image-rootfs-audit.py"
UNIT_REL=platform-image/recipes-security/xkmsd/files/xkmsd.service
UNIT="$ROOT/$UNIT_REL"
RECIPE=platform-image/recipes-security/xkmsd/xkmsd_git.bb
MK="$TMP_ROOT/mk.py"

for tool in python3 openssl; do
	command -v "$tool" >/dev/null || fail "$tool is not on PATH"
done

# mk.py <out> <unit file> [mutation[=arg]...]: a rootfs archive shaped like the
# image's (members ./etc/..., as tar -C <rootfs> . writes them), compressed by
# the suffix of <out> (.tar.zst is written uncompressed, for the zstd shim).
cat >"$MK" <<'EOF'
import io
import os
import sys
import tarfile

out, unit_path, *muts = sys.argv[1:]
DASHES = "-" * 5


def key_header(kind):
    return (DASHES + "BEGIN " + kind + "PRIV" + "ATE KEY" + DASHES).encode()


ELF = b"\x7fELF\x02\x01\x01\x00" + bytes(8)
with open(unit_path, "rb") as fh:
    unit = fh.read()
passwd = ["root:x:0:0:root:/root:/bin/sh",
          "daemon:x:1:1:daemon:/usr/sbin:/sbin/nologin",
          "xkmsd:x:999:999::/var/lib/xkms:/sbin/nologin"]
shadow = ["root:*:20000:0:99999:7:::", "daemon:*:20000:0:99999:7:::", "xkmsd:!:20000::::::"]
group = ["root:x:0:", "daemon:x:1:", "xkmsd:x:999:"]
entries = {}
unread = None


# Finding 1 of docs/platform-image/real-build-checks.md: path -> (mode, gid)
# as a real build installed it. trusted-imx95-image.bb clears both bits of
# each; SETUID_ALLOW holds none of them.
BOOT_SUID = {
    "usr/bin/busybox.suid": (0o4755, 0),
    "usr/bin/mount.util-linux": (0o4755, 0),
    "usr/bin/umount.util-linux": (0o4755, 0),
    "usr/bin/newgrp.shadow": (0o4755, 0),
    "usr/bin/su.shadow": (0o4755, 0),
    "usr/libexec/dbus-daemon-launch-helper": (0o4755, 999),
    "usr/sbin/unix_chkpwd": (0o4755, 0),
}


def d(p, mode=0o755, uid=0, gid=0):
    entries[p] = ("dir", mode, uid, gid, None)


def f(p, data, mode=0o644, uid=0, gid=0):
    entries[p] = ("file", mode, uid, gid, data)


def ln(p, target):
    entries[p] = ("sym", 0o777, 0, 0, target)


for p in ("", "bin", "etc", "etc/systemd", "etc/systemd/system",
          "etc/systemd/system/multi-user.target.wants", "usr", "usr/bin", "usr/sbin", "usr/lib",
          "usr/lib/systemd", "usr/lib/systemd/system", "var", "var/lib"):
    d(p)
d("root", 0o700)
d("tmp", 0o1777)
d("etc/xkms", 0o750, 0, 999)
d("var/lib/xkms", 0o750, 999, 999)
f("bin/busybox", ELF, 0o755)
ln("bin/sh", "busybox")
f("usr/bin/xkmsd", ELF, 0o755)
f("usr/lib/systemd/system/xkmsd.service", unit)
ln("etc/systemd/system/multi-user.target.wants/tee-supplicant.service",
   "/usr/lib/systemd/system/tee-supplicant.service")
# systemd's own fallback preset: a unit no other preset names stays disabled.
d("usr/lib/systemd/system-preset")
f("usr/lib/systemd/system-preset/99-default.preset", b"disable *\n")
f("etc/xkms/xkmsd.yaml", b"log:\n  level: info\n", 0o640, 0, 999)
# A binary that carries the OpenSSH header as a string, as ssh-keygen does.
f("usr/lib/libfake.so", ELF + b"\n" + key_header("OPENSSH ") + b"\n", 0o755)

for mut in muts:
    name, _, arg = mut.partition("=")
    if name == "setuid":
        f("usr/bin/newtool", ELF, 0o4755)
    elif name == "setgid":
        f("usr/bin/grouptool", ELF, 0o2755)
    elif name == "boot-files":
        # The seven files of finding 1 as trusted-imx95-image.bb leaves
        # them: present, their setuid and setgid bits cleared.
        d("usr/libexec")
        for p, (mode, gid) in BOOT_SUID.items():
            f(p, ELF, mode & 0o1777, 0, gid)
    elif name == "boot-suid":
        # One of them with the mode a real build gave it (the recipe step
        # taken out for that path).
        d("usr/libexec")
        mode, gid = BOOT_SUID[arg]
        f(arg, ELF, mode, 0, gid)
    elif name == "empty-pw":
        passwd.append("guest:x:1000:1000::/home/guest:/bin/sh")
        shadow.append("guest::20000:0:99999:7:::")
        group.append("guest:x:1000:")
    elif name == "uid0":
        passwd.append("toor:x:0:0::/root:/bin/sh")
        shadow.append("toor:*:20000:0:99999:7:::")
    elif name == "root-pw":
        shadow[0] = "root:$6$fixture$" + "a" * 20 + ":20000:0:99999:7:::"
    elif name == "uid00":
        # The C library reads 00 as 0: a second root.
        passwd.append("toor:*:00:0::/root:/bin/sh")
    elif name == "bad-ids":
        passwd.append("odd:x:1x:0::/:/sbin/nologin")
        passwd.append("neg:x:-1:0::/:/sbin/nologin")
        passwd.append("gidless:x:1001:+5::/:/sbin/nologin")
        group.append("oddgroup:x:-5:")
    elif name == "pw-marker":
        # arg is built at run time; it sits in every password field shape.
        shadow[0] = "root:$6$" + arg + ":20000:0:99999:7:::"
        passwd.append("guest:" + arg + ":1000:1000::/home/guest:/sbin/nologin")
        passwd.append("broken:" + arg + ":x:0::/:/sbin/nologin")
        shadow.append(arg)
        # A non-root account whose hash sits behind passwd's x, a group
        # password field, and a malformed group line holding the marker.
        passwd.append("shadowed:x:1002:1000::/:/sbin/nologin")
        shadow.append("shadowed:$y$" + arg + ":20000:0:99999:7:::")
        group.append("guests:" + arg + ":1000:")
        group.append("odd:" + arg + ":")
    elif name == "tool":
        f(arg, ELF, 0o755)
    elif name == "key":
        with open(arg, "rb") as fh:
            f("etc/ssl/private/leak.pem", fh.read(), 0o600)
    elif name == "sshkey":
        f("root/id_test", key_header("OPENSSH ") + b"\nnot a key\n", 0o600)
    elif name == "ww-dir":
        d("var/spool", 0o777)
    elif name == "ww-file":
        f("usr/lib/notes.txt", b"notes\n", 0o666)
    elif name == "orphan":
        f("usr/lib/orphan", b"x\n", 0o644, 1234, 0)
    elif name == "sshd-marker":
        # arg is built at run time: option values sshd refuses, globally and
        # in a Match block; the report names each by a literal only.
        f("usr/sbin/sshd", ELF, 0o755)
        d("etc/ssh")
        f("etc/ssh/sshd_config", ("PermitRootLogin " + arg + "\nPasswordAuthentication no " + arg
                                  + "\nKbdInteractiveAuthentication no\nUsePAM " + arg
                                  + "\nMatch User guest\n  PasswordAuthentication " + arg
                                  + "\n  KbdInteractiveAuthentication no " + arg + "\n").encode())
    elif name == "sshd":
        f("usr/sbin/sshd", ELF, 0o755)
        d("etc/ssh")
        if arg == "rootpw":
            f("etc/ssh/sshd_config", b"PermitRootLogin yes\nPasswordAuthentication yes\n")
        elif arg == "keys":
            f("etc/ssh/sshd_config", b"PermitRootLogin prohibit-password\n"
              b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n")
        elif arg in ("keys-ro", "keys-ro-pw"):
            # The debug image: key-only settings first in sshd_config and in
            # sshd_config_readonly (read on a read-only root).
            keys = (b"PermitRootLogin prohibit-password\n"
                    b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n")
            f("etc/ssh/sshd_config", keys + b"UsePAM yes\n")
            f("etc/ssh/sshd_config_readonly",
              (b"PasswordAuthentication yes\n" if arg == "keys-ro-pw" else keys) + b"UsePAM yes\n")
        elif arg == "include":
            d("etc/ssh/sshd_config.d")
            f("etc/ssh/sshd_config.d/10-local.conf", b"PasswordAuthentication no\n")
            f("etc/ssh/sshd_config", b"Include sshd_config.d/*.conf\nPasswordAuthentication yes\n"
              b"KbdInteractiveAuthentication no\n")
        elif arg == "quoted-yes":
            f("etc/ssh/sshd_config", b'PasswordAuthentication "yes"\nKbdInteractiveAuthentication no\n')
        elif arg == "quoted-no":
            f("etc/ssh/sshd_config", b'passwordauthentication "no"\nChallengeResponseAuthentication=\'No\'\n'
              b'PasswordAuthentication yes\n')
        elif arg == "include-quoted":
            d("etc/ssh/sshd_config.d")
            f("etc/ssh/sshd_config.d/50-pw.conf", b"PasswordAuthentication yes\n")
            f("etc/ssh/sshd_config", b'Include "/etc/ssh/sshd_config.d/*.conf"\n'
              b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n")
        elif arg == "include-subdir":
            # glob(3)'s * stops at a /: sshd_config.d/0/no.conf is not read,
            # so its "no" does not hide the drop-in's "yes".
            d("etc/ssh/sshd_config.d")
            d("etc/ssh/sshd_config.d/0")
            f("etc/ssh/sshd_config.d/0/no.conf", b"PasswordAuthentication no\n")
            f("etc/ssh/sshd_config.d/.hidden.conf", b"PasswordAuthentication no\n")
            f("etc/ssh/sshd_config.d/50-pw.conf", b"PasswordAuthentication yes\n")
            f("etc/ssh/sshd_config", b"Include sshd_config.d/*.conf\nKbdInteractiveAuthentication no\n")
        elif arg == "include-linkdir":
            # The drop-in directory is a link: glob follows it to a .conf
            # file outside /etc/ssh, which is read.
            d("usr/share")
            d("usr/share/sshd.d")
            f("usr/share/sshd.d/50-pw.conf", b"PasswordAuthentication yes\n")
            ln("etc/ssh/sshd_config.d", "/usr/share/sshd.d")
            f("etc/ssh/sshd_config", b"Include sshd_config.d/*.conf\nPasswordAuthentication no\n"
              b"KbdInteractiveAuthentication no\n")
        elif arg == "include-unread":
            # Neither under /etc/ssh nor a .conf name: its contents are not kept.
            d("usr/share")
            f("usr/share/sshd-extra", b"PasswordAuthentication yes\n")
            f("etc/ssh/sshd_config", b"Include /usr/share/sshd-extra\nPasswordAuthentication no\n"
              b"KbdInteractiveAuthentication no\n")
        elif arg == "unknown":
            f("etc/ssh/sshd_config", b"PasswordAuthentication maybe\nKbdInteractiveAuthentication no\n")
        elif arg == "extra-arg":
            f("etc/ssh/sshd_config", b"PasswordAuthentication no yes\nKbdInteractiveAuthentication no\n")
        elif arg == "open-quote":
            f("etc/ssh/sshd_config", b'PasswordAuthentication "no\nKbdInteractiveAuthentication no\n')
        elif arg == "match":
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
              b"Match User guest\n  PasswordAuthentication yes\n")
        elif arg == "match-no":
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
              b"Match User guest\n  PasswordAuthentication no\n  X11Forwarding no\n")
        elif arg == "include-twice":
            # The first inclusion cannot override the global no; the second,
            # inside a Match block, enables passwords for guest.
            f("etc/ssh/allow.conf", b"PasswordAuthentication yes\n")
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
              b"Include allow.conf\nMatch User guest\n  Include allow.conf\n")
        elif arg == "include-match-scope":
            # A Match in an included file ends with that file: the UsePAM
            # after the Include is global.
            d("etc/ssh/sshd_config.d")
            f("etc/ssh/sshd_config.d/10-m.conf", b"Match User guest\n  PasswordAuthentication no\n")
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication yes\n"
              b"Include sshd_config.d/*.conf\nUsePAM yes\n")
        elif arg == "include-loop":
            f("etc/ssh/loop.conf", b"Include loop.conf\n")
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
              b"Include loop.conf\n")
        elif arg == "include-cycle":
            f("etc/ssh/a.conf", b"Include b.conf\n")
            f("etc/ssh/b.conf", b"Include a.conf\n")
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
              b"Include a.conf\n")
        elif arg == "include-tilde":
            f("etc/ssh/sshd_config", b"Include ~/pw.conf\nPasswordAuthentication no\n"
              b"KbdInteractiveAuthentication no\n")
        elif arg == "include-many":
            # Each file includes the next twice: 2^13 inclusions in all.
            for i in range(13):
                f(f"etc/ssh/n{i}.conf", f"Include n{i + 1}.conf\nInclude n{i + 1}.conf\n".encode())
            f("etc/ssh/n13.conf", b"# end\n")
            f("etc/ssh/sshd_config", b"PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
              b"Include n0.conf\n")
    elif name == "xkmsd-enabled":
        ln("etc/systemd/system/multi-user.target.wants/xkmsd.service", "/usr/lib/systemd/system/xkmsd.service")
    elif name == "enable-path":
        # Each starts or enables xkmsd.service without a link of its name.
        if arg == "alias":
            ln("etc/systemd/system/xkms.service", "/usr/lib/systemd/system/xkmsd.service")
            ln("etc/systemd/system/multi-user.target.wants/xkms.service", "../xkms.service")
        elif arg == "linked-wants":
            d("usr/share")
            d("usr/share/wants")
            ln("usr/share/wants/xkmsd.service", "/usr/lib/systemd/system/xkmsd.service")
            ln("etc/systemd/system/graphical.target.wants", "/usr/share/wants")
        elif arg == "null-wants":
            ln("etc/systemd/system/multi-user.target.wants/xkmsd.service", "/dev/null")
            d("etc/systemd/system/default.target.wants")
            ln("etc/systemd/system/default.target.wants/xkmsd.service", "../../../../dev/null")
        elif arg == "dropin-wants":
            d("etc/systemd/system/multi-user.target.d")
            f("etc/systemd/system/multi-user.target.d/pull.conf", b"[Unit]\nWants=xkmsd.service\n")
        elif arg == "unit-onfailure":
            f("etc/systemd/system/helper.service", b"[Unit]\nDescription=helper\n"
              b"OnFailure=rescue.service \\\n  xkmsd.service\n[Service]\nExecStart=/bin/true\n")
        elif arg == "trigger":
            f("usr/lib/systemd/system/xkmsd.socket", b"[Socket]\nListenStream=/run/xkms.sock\n")
        elif arg == "spec-prefix":
            f("etc/systemd/system/xkmsd.target", b"[Unit]\nDescription=x\nWants=%p.service\n")
        elif arg == "spec-dropin":
            d("etc/systemd/system/xkmsd.path.d")
            f("etc/systemd/system/xkmsd.path.d/unit.conf", b"[Path]\nUnit=%N.service\n")
        elif arg == "spec-alias":
            f("usr/lib/systemd/system/helper.target", b"[Unit]\nRequires=%Nd.service\n")
            ln("etc/systemd/system/xkms.target", "/usr/lib/systemd/system/helper.target")
        elif arg == "spec-template":
            f("usr/lib/systemd/system/pull@.service", b"[Unit]\nRequires=%i.service\n"
              b"[Service]\nExecStart=/bin/true\n")
        elif arg == "spec-host":
            f("etc/systemd/system/helper.service", b"[Unit]\nWants=xkms%H.service\n"
              b"[Service]\nExecStart=/bin/true\n")
        elif arg == "spec-shared":
            d("etc/systemd/system/target.d")
            f("etc/systemd/system/target.d/pull.conf", b"[Unit]\nWants=%p.service\n")
        elif arg == "spec-benign":
            f("usr/lib/systemd/system/check@.service", b"[Unit]\nBindsTo=%i.device\nAfter=%i.device\n"
              b"[Service]\nExecStart=/bin/true\n")
            f("etc/systemd/system/other.target", b"[Unit]\nWants=%p-helper.service xkmsd%%.service %j.socket\n")
            d("etc/systemd/system/xkmsd-.service.d")
            f("etc/systemd/system/xkmsd-.service.d/10-x.conf", b"[Unit]\nWants=%H.timer\n")
        elif arg == "preset-enable":
            d("etc/systemd/system-preset")
            f("etc/systemd/system-preset/50-local.preset", b"# local\nenable xkms*\n")
        elif arg == "preset-masked":
            d("etc/systemd/system-preset")
            ln("etc/systemd/system-preset/99-default.preset", "/dev/null")
    elif name == "unit-differs":
        f("usr/lib/systemd/system/xkmsd.service", unit + b"# changed\n")
    elif name == "dropin":
        d("etc/systemd/system/xkmsd.service.d")
        f("etc/systemd/system/xkmsd.service.d/override.conf", b"[Service]\nUser=root\n")
    elif name == "shared-dropin":
        # A drop-in for every service (service.d/), which xkmsd.service reads.
        d("etc/systemd/system/service.d")
        d("usr/lib/systemd/system/service.d")
        bodies = {"root": b"[Service]\nUser=root\nNoNewPrivileges=no\n",
                  "comment": b"# a comment only\n",
                  "bad": b"[Service]\nUser root\n",
                  "timeout": b"[Service]\nTimeoutStopFailureMode=abort\n"}
        if arg == "masked":
            # The vendor drop-in is masked by a /dev/null link of its name.
            f("usr/lib/systemd/system/service.d/override.conf", bodies["root"])
            ln("etc/systemd/system/service.d/override.conf", "/dev/null")
        elif arg == "hidden":
            # A same-named file in /etc hides the vendor one.
            f("usr/lib/systemd/system/service.d/override.conf", bodies["root"])
            f("etc/systemd/system/service.d/override.conf", bodies["comment"])
        elif arg == "vendor":
            f("usr/lib/systemd/system/service.d/50-x.conf", bodies["root"])
        elif arg == "specific":
            # A name-specific drop-in hides a type-wide one of its name
            # wherever each lies: the /usr/lib one is applied, not hidden.
            d("usr/lib/systemd/system/xkmsd.service.d")
            f("usr/lib/systemd/system/xkmsd.service.d/override.conf", bodies["root"])
            f("etc/systemd/system/service.d/override.conf", bodies["comment"])
        elif arg in ("alias", "alias-collision"):
            # An alias of xkmsd.service: its drop-ins apply to xkmsd.service.
            ln("etc/systemd/system/xkms.service", "/usr/lib/systemd/system/xkmsd.service")
            d("etc/systemd/system/xkms.service.d")
            f("etc/systemd/system/xkms.service.d/override.conf", bodies["root"])
            if arg == "alias-collision":
                # Between two names of a unit systemd's order is not fixed.
                d("etc/systemd/system/xkmsd.service.d")
                f("etc/systemd/system/xkmsd.service.d/override.conf", bodies["comment"])
        elif arg == "fragment-link":
            # xkmsd.service is a link to another unit file: that name's
            # drop-ins (and its dash prefix's) apply too.
            ln("etc/systemd/system/xkmsd.service", "/usr/lib/systemd/system/xkmsd-real.service")
            f("usr/lib/systemd/system/xkmsd-real.service", unit)
            d("usr/lib/systemd/system/xkmsd-.service.d")
            f("usr/lib/systemd/system/xkmsd-.service.d/override.conf", bodies["root"])
        else:
            f("etc/systemd/system/service.d/override.conf", bodies[arg])
    elif name == "run-unit":
        for p in ("run", "run/systemd", "run/systemd/system"):
            d(p)
        f("run/systemd/system/xkmsd.service", unit.replace(b"NoNewPrivileges=yes", b"NoNewPrivileges=no"))
    elif name == "vendor-wants":
        d("usr/lib/systemd/system/multi-user.target.wants")
        ln("usr/lib/systemd/system/multi-user.target.wants/xkmsd.service", "../xkmsd.service")
    elif name == "xkmsd-writable":
        d("etc/xkms", 0o770, 0, 999)
    elif name == "xkms-link":
        yaml = b"log:\n  level: info\n"
        del entries["etc/xkms/xkmsd.yaml"]
        if arg == "daemon":
            f("var/lib/xkms/config.yaml", yaml, 0o640, 999, 999)
            ln("etc/xkms/xkmsd.yaml", "/var/lib/xkms/config.yaml")
        elif arg == "dangling":
            ln("etc/xkms/xkmsd.yaml", "/var/lib/xkms/gone.yaml")
        elif arg == "root":
            # A relative link to an absolute one: a chain, root-owned throughout.
            d("usr/share")
            d("usr/share/xkms")
            f("usr/share/xkms/xkmsd.yaml", yaml)
            ln("usr/share/xkms/current.yaml", "/usr/share/xkms/xkmsd.yaml")
            ln("etc/xkms/xkmsd.yaml", "../../usr/share/xkms/current.yaml")
        elif arg == "loop":
            ln("etc/xkms/xkmsd.yaml", "loop.yaml")
            ln("etc/xkms/loop.yaml", "./xkmsd.yaml")
        elif arg == "dir":
            # A root-owned directory reached through a link, holding a file
            # the daemon owns.
            f("etc/xkms/xkmsd.yaml", yaml, 0o640, 0, 999)
            d("usr/share")
            d("usr/share/xkms-conf")
            f("usr/share/xkms-conf/policy.yaml", yaml, 0o644, 999, 999)
            ln("etc/xkms/conf.d", "/usr/share/xkms-conf")
        elif arg == "noroot":
            del entries[""]
        else:
            sys.exit(f"mk.py: unknown xkms-link {arg}")
    elif name == "dev-profile":
        # The development xkmsd profile the debug image installs: its
        # configuration, its provisioning step, the repository's drop-in that
        # starts xkmsd on it, and the link that enables the unit. arg names one
        # part to leave out (config, provision, dropin, enable), "noexec" (the
        # provisioning step without an execute bit) or "extra", a drop-in that
        # sets one more line; "shared" or "etc" installs the repository's
        # drop-in, the same name and content, in the shared service.d/ or under
        # /etc instead.
        if arg not in ("", "config", "provision", "noexec", "dropin", "enable", "extra", "shared", "etc"):
            sys.exit(f"mk.py: unknown dev-profile {arg}")
        if arg != "config":
            f("etc/xkms/xkmsd-dev.yaml", b"log:\n  level: debug\n", 0o640, 0, 999)
        if arg != "provision":
            d("usr/libexec")
            f("usr/libexec/xkmsd-dev-provision", b"#!/bin/sh\n", 0o644 if arg == "noexec" else 0o755)
        if arg != "dropin":
            with open(os.path.join(os.path.dirname(unit_path), "..", "dev", "50-xkmsd-dev.conf"), "rb") as fh:
                dropin = fh.read()
            if arg == "extra":
                dropin += b"User=root\n"
            dropin_dir = {"shared": "usr/lib/systemd/system/service.d",
                          "etc": "etc/systemd/system/xkmsd.service.d"}.get(
                              arg, "usr/lib/systemd/system/xkmsd.service.d")
            d(dropin_dir)
            f(f"{dropin_dir}/50-xkmsd-dev.conf", dropin)
        if arg != "enable":
            ln("etc/systemd/system/multi-user.target.wants/xkmsd.service", "/usr/lib/systemd/system/xkmsd.service")
    elif name == "dev-helper":
        # The provisioning step of a dev-profile fixture (given after it),
        # installed otherwise: "0700" root-only, "gw"/"ow" group- or
        # world-writable, "uid" owned by xkmsd, "pdir" in a directory xkmsd
        # can write, "link"/"linkok" a link to a copy xkmsd can write / that
        # only root can.
        helper = "usr/libexec/xkmsd-dev-provision"
        body = b"#!/bin/sh\n"
        if arg == "0700":
            f(helper, body, 0o700)
        elif arg == "gw":
            f(helper, body, 0o775, 0, 999)
        elif arg == "ow":
            f(helper, body, 0o757)
        elif arg == "uid":
            f(helper, body, 0o755, 999, 999)
        elif arg == "pdir":
            d("usr/libexec", 0o775, 0, 999)
        elif arg in ("link", "linkok"):
            d("usr/share")
            d("usr/share/xkms-dev")
            if arg == "link":
                f("usr/share/xkms-dev/provision", body, 0o775, 0, 999)
            else:
                f("usr/share/xkms-dev/provision", body, 0o755)
            ln(helper, "/usr/share/xkms-dev/provision")
        else:
            sys.exit(f"mk.py: unknown dev-helper {arg}")
    elif name == "dev-config":
        # Something at /etc/xkms/xkmsd-dev.yaml that does not resolve to a
        # file: a dangling link, two links to each other, or /etc/xkms
        # itself a dangling link.
        if arg == "dangling":
            ln("etc/xkms/xkmsd-dev.yaml", "/usr/share/xkms/xkmsd-dev.yaml")
        elif arg == "loop":
            ln("etc/xkms/xkmsd-dev.yaml", "xkmsd-dev-loop.yaml")
            ln("etc/xkms/xkmsd-dev-loop.yaml", "./xkmsd-dev.yaml")
        elif arg == "dirlink":
            for p in [p for p in entries if p == "etc/xkms" or p.startswith("etc/xkms/")]:
                del entries[p]
            ln("etc/xkms", "/usr/share/xkms-etc")
        else:
            sys.exit(f"mk.py: unknown dev-config {arg}")
    elif name == "no-xkmsd":
        del entries["usr/bin/xkmsd"]
    elif name == "unread":
        # arg: shadow-big, shadow-link or passwd-big. root's password field
        # is empty in each: an account file the audit could not read must
        # not read as "locked".
        shadow[0] = "root::20000:0:99999:7:::"
        if arg in ("shadow-big", "passwd-big"):
            pad = ["pad%05d:*:20000:0:99999:7:::" % i for i in range(40000)]
            if arg == "shadow-big":
                shadow.extend(pad)
            else:
                passwd.extend(p.replace(":*:20000:0:99999:7:::", ":x:2000:2000::/:/sbin/nologin")
                              for p in pad)
        elif arg != "shadow-link":
            sys.exit(f"mk.py: unknown unread {arg}")
        unread = arg
    else:
        sys.exit(f"mk.py: unknown mutation {mut}")

f("etc/passwd", ("\n".join(passwd) + "\n").encode())
f("etc/shadow", ("\n".join(shadow) + "\n").encode(), 0o400)
f("etc/group", ("\n".join(group) + "\n").encode())
if unread == "shadow-link":
    # etc/shadow links to a name the audit does not keep whole.
    d("usr/share")
    entries["usr/share/shadow-base"] = entries.pop("etc/shadow")
    ln("etc/shadow", "../usr/share/shadow-base")

mode = {"gz": "w:gz", "xz": "w:xz", "bz2": "w:bz2"}.get(out.rsplit(".", 1)[-1], "w")
with tarfile.open(out, mode, format=tarfile.PAX_FORMAT) as tf:
    for p in sorted(entries):
        kind, perm, uid, gid, data = entries[p]
        ti = tarfile.TarInfo("./" + p if p else ".")
        ti.mode, ti.uid, ti.gid, ti.mtime = perm, uid, gid, 0
        if kind == "dir":
            ti.type = tarfile.DIRTYPE
            tf.addfile(ti)
        elif kind == "sym":
            ti.type, ti.linkname = tarfile.SYMTYPE, data
            tf.addfile(ti)
        else:
            ti.size = len(data)
            tf.addfile(ti, io.BytesIO(data))
EOF

# mk <name> [mutation...]: builds $TMP_ROOT/<name>.
mk() {
	local name=$1
	shift
	python3 "$MK" "$TMP_ROOT/$name" "$UNIT" "$@" || fail "mk.py $name $*"
}
audit() { run python3 "$AUD" "$@"; }
# mkdebug NAME MUTATION...: a debug image fixture, which always carries the
# development xkmsd profile (check h requires it under --profile debug), so a
# debug case fails or passes on what it names alone.
mkdebug() { mk "$@" dev-profile; }

mk clean.tar
audit --tar "$TMP_ROOT/clean.tar" --repo "$ROOT"
check "a clean production rootfs passes every check, the unit identical to the repo's" 0 \
	"PASS setuid:" "PASS accounts:" "PASS debug-tools:" "PASS private-keys:" "PASS world-writable:" \
	"PASS ownership:" "PASS sshd: no OpenSSH server" \
	"PASS units: xkmsd.service installed, not enabled as $RECIPE sets SYSTEMD_AUTO_ENABLE \"disable\"" \
	"identical to platform-image/recipes-security/xkmsd/files/xkmsd.service" "PASS xkmsd-perms:" \
	"INFO units: enabled: multi-user.target.wants/tee-supplicant.service" "INFO accounts: login shell root: /bin/sh" \
	"SUMMARY rootfs-audit: PASS"
[[ $OUT == *"libfake.so"* ]] && fail "a binary holding the OpenSSH header string is not a key" "$OUT"

# a. setuid and setgid files.
mk setuid.tar setuid
audit --tar "$TMP_ROOT/setuid.tar"
check "a setuid binary not in the allow-list fails" 1 \
	"FAIL setuid: /usr/bin/newtool setuid mode 4755 uid 0 gid 0, not in the allow-list" "SUMMARY rootfs-audit: FAIL"
mk setgid.tar setgid
audit --tar "$TMP_ROOT/setgid.tar"
check "a setgid binary not in the allow-list fails" 1 "FAIL setuid: /usr/bin/grouptool setgid mode 2755"
# Finding 1 of docs/platform-image/real-build-checks.md: the allow-list is empty, and the image
# recipe clears the bits of the seven files a real build carries. The files as
# the recipe leaves them pass; one more setuid file fails; each of the seven
# with its build-time setuid bit fails, naming it.
mk boot.tar boot-files
audit --tar "$TMP_ROOT/boot.tar"
check "the seven files of finding 1 with their bits cleared pass check a" 0 \
	"PASS setuid: no setuid or setgid file outside the allow-list (0 found)" "SUMMARY rootfs-audit: PASS"
mk boot-more.tar boot-files setuid
audit --tar "$TMP_ROOT/boot-more.tar"
check "the seven cleared files plus one more setuid file fail check a, naming it" 1 \
	"FAIL setuid: /usr/bin/newtool setuid mode 4755 uid 0 gid 0, not in the allow-list"
for sp in usr/bin/busybox.suid usr/bin/mount.util-linux usr/bin/umount.util-linux \
	usr/bin/newgrp.shadow usr/bin/su.shadow usr/sbin/unix_chkpwd; do
	mk boot-suid.tar boot-files "boot-suid=$sp"
	audit --tar "$TMP_ROOT/boot-suid.tar"
	check "/$sp with its setuid bit fails check a" 1 \
		"FAIL setuid: /$sp setuid mode 4755 uid 0 gid 0, not in the allow-list"
done
mk boot-suid.tar boot-files boot-suid=usr/libexec/dbus-daemon-launch-helper
audit --tar "$TMP_ROOT/boot-suid.tar"
check "/usr/libexec/dbus-daemon-launch-helper with its setuid bit fails check a" 1 \
	"FAIL setuid: /usr/libexec/dbus-daemon-launch-helper setuid mode 4755 uid 0 gid 999, not in the allow-list"

# b. accounts.
mk empty-pw.tar empty-pw
audit --tar "$TMP_ROOT/empty-pw.tar"
check "an empty password field fails" 1 "FAIL accounts: guest has an empty password field" \
	"INFO accounts: login shell guest: /bin/sh"
mk uid0.tar uid0
audit --tar "$TMP_ROOT/uid0.tar"
check "a second uid-0 account fails" 1 "FAIL accounts: toor has uid 0: a second root account"
mk root-pw.tar root-pw
audit --tar "$TMP_ROOT/root-pw.tar"
check "root with a usable password fails in production" 1 "FAIL accounts: root has a usable password hash (production profile)"
mkdebug root-pw-debug.tar root-pw
audit --tar "$TMP_ROOT/root-pw-debug.tar" --profile debug
check "root with a usable password is INFO in the debug profile" 0 "INFO accounts: root has a usable password hash (debug profile)"
mk uid00.tar uid00
audit --tar "$TMP_ROOT/uid00.tar"
check "a uid of 00 is uid 0: a second root account fails" 1 "FAIL accounts: toor has uid 0: a second root account"
mk bad-ids.tar bad-ids
audit --tar "$TMP_ROOT/bad-ids.tar"
check "a uid or gid that is not a decimal number fails as malformed" 1 \
	"FAIL accounts: /etc/passwd line 4 is malformed" "FAIL accounts: /etc/passwd line 5 is malformed" \
	"FAIL accounts: /etc/passwd line 6 is malformed" "FAIL accounts: /etc/group line 4 is malformed"
# An account file in the archive whose contents were not read is unknown, not
# empty: root's empty password field behind it must not read as locked.
mk shadow-big.tar unread=shadow-big
audit --tar "$TMP_ROOT/shadow-big.tar"
check "a shadow file larger than the audit reads fails, its password fields unknown" 1 \
	"FAIL accounts: /etc/shadow: /etc/shadow not read (larger than 1048576 bytes" \
	"the accounts and password fields it holds are unknown" "SUMMARY rootfs-audit: FAIL"
[[ $OUT == *"root password locked"* ]] && fail "an unread shadow file reads as root locked" "$OUT"
mk shadow-link.tar unread=shadow-link
audit --tar "$TMP_ROOT/shadow-link.tar"
check "a shadow file reached through a link to a name the audit does not keep fails" 1 \
	"FAIL accounts: /etc/shadow: /usr/share/shadow-base not read" "SUMMARY rootfs-audit: FAIL"
mk passwd-big.tar unread=passwd-big
audit --tar "$TMP_ROOT/passwd-big.tar"
check "a passwd file larger than the audit reads fails as unread, not as missing" 1 \
	"FAIL accounts: /etc/passwd: /etc/passwd not read (larger than 1048576 bytes" \
	"FAIL ownership: no /etc/passwd or /etc/group to resolve owners against"
[[ $OUT == *"no /etc/passwd in the archive"* ]] && fail "an unread passwd file reads as missing" "$OUT"
# No password field, hash or anything derived from one is printed: a marker
# built at run time sits in each and appears nowhere in the output.
MARK="m${RANDOM}x$$"
HALF=$MARK
MARK="${MARK}q${MARK}"
mk pw-marker.tar "pw-marker=$MARK"
for prof in production debug; do
	audit --tar "$TMP_ROOT/pw-marker.tar" --profile "$prof"
	check "password fields are reported by class only ($prof)" 1 "root has a usable password hash ($prof profile)" \
		"guest has a usable password hash" "FAIL accounts: /etc/passwd line 5 is malformed" \
		"FAIL accounts: /etc/shadow line 4 is malformed" "INFO accounts: shadowed has a usable password hash" \
		"FAIL accounts: /etc/group line 5 is malformed"
	[[ $OUT != *"FAIL ownership"* ]] || fail "the group with a password field resolves gid 1000 ($prof)" "$OUT"
	# Half the marker too: a slice of a field is as much a leak as the field.
	[[ $OUT == *"$HALF"* ]] && fail "the audit printed a password field or part of one ($prof)" "$OUT"
done

# c. debug and admin tools.
mk gdb.tar tool=usr/bin/gdb
audit --tar "$TMP_ROOT/gdb.tar"
check "gdb in the production profile fails" 1 "FAIL debug-tools: /usr/bin/gdb (debugger)"
mkdebug gdb-debug.tar tool=usr/bin/gdb
audit --tar "$TMP_ROOT/gdb-debug.tar" --profile debug
check "gdb in the debug profile is INFO" 0 "INFO debug-tools: /usr/bin/gdb (debugger)" "SUMMARY rootfs-audit: PASS"
mk tools.tar tool=usr/bin/tpm2_getcap tool=usr/bin/opkg tool=usr/bin/aarch64-poky-linux-gcc tool=usr/sbin/tcpdump
audit --tar "$TMP_ROOT/tools.tar"
check "tpm2-tools, a package manager, a compiler and tcpdump fail in production" 1 \
	"/usr/bin/tpm2_getcap (tpm2-tools)" "/usr/bin/opkg (package manager)" \
	"/usr/bin/aarch64-poky-linux-gcc (compiler)" "/usr/sbin/tcpdump (packet capture)"

# d. private keys, generated at run time; the contents are never printed.
openssl genpkey -algorithm ED25519 -out "$TMP_ROOT/key.pem" 2>/dev/null || fail "openssl genpkey"
mk key.tar "key=$TMP_ROOT/key.pem"
audit --tar "$TMP_ROOT/key.tar"
check "a PEM private key file fails, named by path" 1 "FAIL private-keys: /etc/ssl/private/leak.pem: PEM private-key header"
mapfile -t keylines <"$TMP_ROOT/key.pem"
[[ $OUT == *"${keylines[1]}"* ]] && fail "the audit printed the key's contents" "$OUT"
mk sshkey.tar sshkey
audit --tar "$TMP_ROOT/sshkey.tar"
check "an OpenSSH private key file fails" 1 "FAIL private-keys: /root/id_test: OpenSSH private-key header"

# e. world-writable.
mk ww-dir.tar ww-dir
audit --tar "$TMP_ROOT/ww-dir.tar"
check "a world-writable directory without the sticky bit fails" 1 \
	"FAIL world-writable: /var/spool directory mode 0777 without the sticky bit"
[[ $OUT == *"/tmp directory"* ]] && fail "/tmp (1777) is not a world-writable finding" "$OUT"
mk ww-file.tar ww-file
audit --tar "$TMP_ROOT/ww-file.tar"
check "a world-writable file fails" 1 "FAIL world-writable: /usr/lib/notes.txt file mode 0666"

# f. ownership.
mk orphan.tar orphan
audit --tar "$TMP_ROOT/orphan.tar"
check "a file owned by a uid with no passwd entry fails" 1 \
	"FAIL ownership: /usr/lib/orphan owner uid 1234 has no passwd entry"

# g. sshd.
mkdebug sshd-rootpw.tar sshd=rootpw
audit --tar "$TMP_ROOT/sshd-rootpw.tar" --profile debug
check "sshd with password root login fails" 1 "INFO sshd: /usr/sbin/sshd present" \
	"FAIL sshd: PasswordAuthentication yes" "FAIL sshd: PermitRootLogin yes: root logs in with a password"
mkdebug sshd-default.tar sshd=default
audit --tar "$TMP_ROOT/sshd-default.tar" --profile debug
check "sshd on OpenSSH's defaults allows passwords and fails" 1 \
	"no /etc/ssh/sshd_config: OpenSSH's defaults apply" "FAIL sshd: PasswordAuthentication yes"
mkdebug sshd-keys.tar sshd=keys
audit --tar "$TMP_ROOT/sshd-keys.tar" --profile debug
check "sshd with keys only passes, present as INFO" 0 "INFO sshd: /usr/sbin/sshd present" "PASS sshd: sshd accepts no password"
# The production image installs no ssh server: any sshd fails there, a
# key-only one included (the debug image's server is key-only).
audit --tar "$TMP_ROOT/sshd-keys.tar"
check "production: a key-only sshd fails" 1 \
	"FAIL sshd: /usr/sbin/sshd present: the production image installs no ssh server"
mkdebug sshd-ro.tar sshd=keys-ro
audit --tar "$TMP_ROOT/sshd-ro.tar" --profile debug
check "debug: key-only sshd_config and sshd_config_readonly pass" 0 \
	"KbdInteractiveAuthentication no, UsePAM yes (/etc/ssh/sshd_config_readonly)" "PASS sshd: sshd accepts no password"
mkdebug sshd-ro-pw.tar sshd=keys-ro-pw
audit --tar "$TMP_ROOT/sshd-ro-pw.tar" --profile debug
check "debug: a password in sshd_config_readonly fails" 1 \
	"FAIL sshd: PasswordAuthentication yes: password authentication is permitted (/etc/ssh/sshd_config_readonly)"
mkdebug sshd-include.tar sshd=include
audit --tar "$TMP_ROOT/sshd-include.tar" --profile debug
check "an Include read first wins over a later line of sshd_config" 0 "PasswordAuthentication no" "PASS sshd:"
# OpenSSH's quoting, keyword case, = separator and first-match rule.
mkdebug sshd-quoted-yes.tar sshd=quoted-yes
audit --tar "$TMP_ROOT/sshd-quoted-yes.tar" --profile debug
check "PasswordAuthentication \"yes\" fails" 1 "FAIL sshd: PasswordAuthentication yes: password authentication is permitted"
mkdebug sshd-quoted-no.tar sshd=quoted-no
audit --tar "$TMP_ROOT/sshd-quoted-no.tar" --profile debug
check "PasswordAuthentication \"no\" passes, the first value wins" 0 \
	"PasswordAuthentication no, KbdInteractiveAuthentication no" "PASS sshd: sshd accepts no password"
mkdebug sshd-include-quoted.tar sshd=include-quoted
audit --tar "$TMP_ROOT/sshd-include-quoted.tar" --profile debug
check "a quoted Include glob is expanded and its drop-in's yes fails" 1 \
	"FAIL sshd: PasswordAuthentication yes: password authentication is permitted"
mkdebug sshd-include-subdir.tar sshd=include-subdir
audit --tar "$TMP_ROOT/sshd-include-subdir.tar" --profile debug
check "an Include * matches neither a subdirectory nor a dot file" 1 \
	"FAIL sshd: PasswordAuthentication yes: password authentication is permitted"
mkdebug sshd-include-linkdir.tar sshd=include-linkdir
audit --tar "$TMP_ROOT/sshd-include-linkdir.tar" --profile debug
check "an Include through a linked directory outside /etc/ssh is followed and its yes fails" 1 \
	"FAIL sshd: PasswordAuthentication yes: password authentication is permitted"
mkdebug sshd-include-unread.tar sshd=include-unread
audit --tar "$TMP_ROOT/sshd-include-unread.tar" --profile debug
check "an included file whose contents were not kept fails" 1 "FAIL sshd: /usr/share/sshd-extra: not read"
mkdebug sshd-unknown.tar sshd=unknown
audit --tar "$TMP_ROOT/sshd-unknown.tar" --profile debug
check "a PasswordAuthentication value sshd does not support fails" 1 \
	"FAIL sshd: PasswordAuthentication (/etc/ssh/sshd_config line 1): not a value sshd supports (yes, no)"
mkdebug sshd-extra-arg.tar sshd=extra-arg
audit --tar "$TMP_ROOT/sshd-extra-arg.tar" --profile debug
check "a second argument fails" 1 "FAIL sshd: PasswordAuthentication (/etc/ssh/sshd_config line 1): not a value" \
	"FAIL sshd: PasswordAuthentication (unsupported): password authentication is permitted" \
	"INFO sshd: PermitRootLogin prohibit-password, PasswordAuthentication (unsupported), KbdInteractiveAuthentication no, UsePAM no"
mkdebug sshd-open-quote.tar sshd=open-quote
audit --tar "$TMP_ROOT/sshd-open-quote.tar" --profile debug
check "an unclosed quote fails" 1 "FAIL sshd: /etc/ssh/sshd_config line 1: PasswordAuthentication: a quote is not closed"
mkdebug sshd-match.tar sshd=match
audit --tar "$TMP_ROOT/sshd-match.tar" --profile debug
check "a Match block enabling passwords fails" 1 \
	"FAIL sshd: /etc/ssh/sshd_config line 4: PasswordAuthentication yes in the Match block of /etc/ssh/sshd_config line 3"
mkdebug sshd-match-no.tar sshd=match-no
audit --tar "$TMP_ROOT/sshd-match-no.tar" --profile debug
check "a Match block keeping passwords off passes" 0 "INFO sshd: /etc/ssh/sshd_config line 3: Match blocks are not evaluated" \
	"PASS sshd: sshd accepts no password"
mkdebug sshd-include-twice.tar sshd=include-twice
audit --tar "$TMP_ROOT/sshd-include-twice.tar" --profile debug
check "a file included again inside a Match block is read again there and its yes fails" 1 \
	"FAIL sshd: /etc/ssh/allow.conf line 1: PasswordAuthentication yes in the Match block of /etc/ssh/sshd_config line 4"
mkdebug sshd-include-match-scope.tar sshd=include-match-scope
audit --tar "$TMP_ROOT/sshd-include-match-scope.tar" --profile debug
check "a Match in an included file ends with that file" 1 \
	"FAIL sshd: KbdInteractiveAuthentication yes with UsePAM yes: password login through PAM is permitted"
mkdebug sshd-include-loop.tar sshd=include-loop
audit --tar "$TMP_ROOT/sshd-include-loop.tar" --profile debug
check "a file that includes itself fails" 1 "FAIL sshd: /etc/ssh/loop.conf: includes itself (an Include loop)"
mkdebug sshd-include-cycle.tar sshd=include-cycle
audit --tar "$TMP_ROOT/sshd-include-cycle.tar" --profile debug
check "two files that include each other fail" 1 "FAIL sshd: /etc/ssh/a.conf: includes itself (an Include loop)"
mkdebug sshd-include-tilde.tar sshd=include-tilde
audit --tar "$TMP_ROOT/sshd-include-tilde.tar" --profile debug
check "an Include path starting with ~ fails" 1 \
	"FAIL sshd: /etc/ssh/sshd_config line 1: an Include path starting with ~ is not resolved"
mkdebug sshd-include-many.tar sshd=include-many
audit --tar "$TMP_ROOT/sshd-include-many.tar" --profile debug
check "more inclusions than the audit reads fails" 1 "inclusions in all; the options of the rest are unknown"
# Option values sshd refuses are named by the literal (unsupported) only,
# globally and in a Match block: the run-time marker MARK is never printed.
mkdebug sshd-marker.tar "sshd-marker=$MARK"
audit --tar "$TMP_ROOT/sshd-marker.tar" --profile debug
check "sshd option values are reported by literal only" 1 \
	"FAIL sshd: PermitRootLogin (/etc/ssh/sshd_config line 1): not a value sshd supports (yes, prohibit-password, without-password, forced-commands-only, no)" \
	"FAIL sshd: PasswordAuthentication (/etc/ssh/sshd_config line 2): not a value sshd supports (yes, no)" \
	"FAIL sshd: UsePAM (/etc/ssh/sshd_config line 4): not a value sshd supports (yes, no)" \
	"FAIL sshd: /etc/ssh/sshd_config line 6: PasswordAuthentication (unsupported) in the Match block of /etc/ssh/sshd_config line 5: password login may be permitted" \
	"FAIL sshd: /etc/ssh/sshd_config line 7: KbdInteractiveAuthentication (unsupported) in the Match block of /etc/ssh/sshd_config line 5" \
	"FAIL sshd: PasswordAuthentication (unsupported): password authentication is permitted" \
	"INFO sshd: PermitRootLogin (unsupported), PasswordAuthentication (unsupported), KbdInteractiveAuthentication no, UsePAM (unsupported)"
[[ $OUT == *"$HALF"* ]] && fail "the sshd check printed an option value read from the image" "$OUT"

# h. enabled units and the xkmsd unit.
# The image enables xkmsd.service exactly when the recipe's SYSTEMD_AUTO_ENABLE
# says "enable": the repository's recipe says "disable"; a copy of the
# repository whose recipe says "enable" proves the other direction.
# shellcheck disable=SC2016 # ${PN} is BitBake's, matched literally
[[ $(<"$ROOT/$RECIPE") == *'SYSTEMD_AUTO_ENABLE:${PN} = "disable"'* ]] ||
	fail "the test assumes $RECIPE sets SYSTEMD_AUTO_ENABLE disable"
repo_with() { # DIR VALUE: a repository copy holding the unit and a recipe set to VALUE
	mkdir -p "$1/${UNIT_REL%/*}"
	cp "$UNIT" "$1/$UNIT_REL"
	python3 - "$ROOT/$RECIPE" "$1/$RECIPE" "$2" <<'PY'
import re, sys
src, dst, value = sys.argv[1:]
body = open(src, encoding="utf-8").read()
body, n = re.subn(r'^(SYSTEMD_AUTO_ENABLE:\$\{PN\} = )"disable"', r'\1"%s"' % value, body, flags=re.M)
assert n == 1, n
open(dst, "w", encoding="utf-8").write(body)
PY
}
repo_with "$TMP_ROOT/repo-enable" enable
mk enabled.tar xkmsd-enabled
audit --tar "$TMP_ROOT/enabled.tar"
check "xkmsd.service enabled while the recipe says disable fails" 1 \
	"FAIL units: xkmsd.service is enabled (/etc/systemd/system/multi-user.target.wants/xkmsd.service); $RECIPE sets SYSTEMD_AUTO_ENABLE \"disable\""
audit --tar "$TMP_ROOT/clean.tar" --repo "$TMP_ROOT/repo-enable"
check "xkmsd.service not enabled while the recipe says enable fails" 1 \
	"FAIL units: xkmsd.service is not enabled (no etc/systemd/system/*.wants/ link); $RECIPE sets SYSTEMD_AUTO_ENABLE \"enable\""
audit --tar "$TMP_ROOT/enabled.tar" --repo "$TMP_ROOT/repo-enable"
check "xkmsd.service enabled as the recipe says enable passes" 0 \
	"PASS units: xkmsd.service enabled as $RECIPE sets SYSTEMD_AUTO_ENABLE \"enable\"" \
	"INFO units: enabled: multi-user.target.wants/xkmsd.service"
# Every other way xkmsd.service is started or enabled at boot fails while the
# recipe says disable.
DIS="; $RECIPE sets SYSTEMD_AUTO_ENABLE \"disable\""
mk enable-alias.tar enable-path=alias
audit --tar "$TMP_ROOT/enable-alias.tar"
check "xkmsd.service enabled through an alias fails" 1 \
	"FAIL units: xkmsd.service is enabled (/etc/systemd/system/multi-user.target.wants/xkms.service)$DIS"
mk enable-linked-wants.tar enable-path=linked-wants
audit --tar "$TMP_ROOT/enable-linked-wants.tar"
check "xkmsd.service enabled in a .wants directory that is a link fails" 1 \
	"FAIL units: xkmsd.service is enabled (/etc/systemd/system/graphical.target.wants/xkmsd.service)$DIS"
mk enable-null-wants.tar enable-path=null-wants
audit --tar "$TMP_ROOT/enable-null-wants.tar" --repo "$TMP_ROOT/repo-enable"
check "a .wants link to /dev/null does not enable xkmsd.service" 1 \
	"FAIL units: xkmsd.service is not enabled"
mk enable-dropin-wants.tar enable-path=dropin-wants
audit --tar "$TMP_ROOT/enable-dropin-wants.tar"
check "a drop-in of another unit that wants xkmsd.service fails" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/multi-user.target.d/pull.conf line 2: [Unit] Wants= names it$DIS"
mk enable-unit-onfailure.tar enable-path=unit-onfailure
audit --tar "$TMP_ROOT/enable-unit-onfailure.tar"
check "a unit whose continued OnFailure= names xkmsd.service fails" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/helper.service line 3: [Unit] OnFailure= names it$DIS"
mk enable-trigger.tar enable-path=trigger
audit --tar "$TMP_ROOT/enable-trigger.tar"
check "a socket unit of xkmsd.service's name fails" 1 \
	"FAIL units: xkmsd.service may be started: /usr/lib/systemd/system/xkmsd.socket activates the service of its name$DIS"
mk enable-spec-prefix.tar enable-path=spec-prefix
audit --tar "$TMP_ROOT/enable-spec-prefix.tar"
check "a unit whose Wants=%p.service expands to xkmsd.service fails" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/xkmsd.target line 3: [Unit] Wants= %p.service names it (xkmsd.service)$DIS"
mk enable-spec-dropin.tar enable-path=spec-dropin
audit --tar "$TMP_ROOT/enable-spec-dropin.tar"
check "a drop-in whose Unit=%N.service expands in its directory's unit fails" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/xkmsd.path.d/unit.conf line 2: [Path] Unit= %N.service names it (xkmsd.service)$DIS"
mk enable-spec-alias.tar enable-path=spec-alias
audit --tar "$TMP_ROOT/enable-spec-alias.tar"
check "a specifier expands under the alias name a unit file is linked as" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/xkms.target line 2: [Unit] Requires= %Nd.service names it (xkmsd.service)$DIS"
mk enable-spec-template.tar enable-path=spec-template
audit --tar "$TMP_ROOT/enable-spec-template.tar"
check "a template's Requires=%i.service is unknown and fails closed" 1 \
	"FAIL units: xkmsd.service may be started: /usr/lib/systemd/system/pull@.service line 2: [Unit] Requires= %i.service holds a specifier the audit does not expand: what it starts is unknown$DIS"
mk enable-spec-host.tar enable-path=spec-host
audit --tar "$TMP_ROOT/enable-spec-host.tar"
check "a host specifier that may complete xkmsd.service fails closed" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/helper.service line 2: [Unit] Wants= xkms%H.service holds a specifier the audit does not expand: what it starts is unknown$DIS"
mk enable-spec-shared.tar enable-path=spec-shared
audit --tar "$TMP_ROOT/enable-spec-shared.tar"
check "a name specifier in a type-wide drop-in fails closed" 1 \
	"FAIL units: xkmsd.service may be started: /etc/systemd/system/target.d/pull.conf line 2: [Unit] Wants= %p.service holds a specifier the audit does not expand"
mk enable-spec-benign.tar enable-path=spec-benign
audit --tar "$TMP_ROOT/enable-spec-benign.tar" --repo "$ROOT"
check "specifiers that cannot name xkmsd.service pass" 0 "PASS units:" "SUMMARY rootfs-audit: PASS"
mk enable-preset.tar enable-path=preset-enable
audit --tar "$TMP_ROOT/enable-preset.tar"
check "a preset enabling xkmsd.service fails" 1 \
	"FAIL units: xkmsd.service may be enabled at first boot: /etc/systemd/system-preset/50-local.preset line 2: enable xkms* matches xkmsd.service$DIS"
mk enable-preset-masked.tar enable-path=preset-masked
audit --tar "$TMP_ROOT/enable-preset-masked.tar"
check "no preset rule for xkmsd.service fails" 1 \
	"FAIL units: xkmsd.service may be enabled at first boot: no preset rule matches xkmsd.service, which systemd then enables$DIS"
mk differs.tar unit-differs
audit --tar "$TMP_ROOT/differs.tar"
check "a changed unit is not compared without --repo" 0 "INFO units: /usr/lib/systemd/system/xkmsd.service not compared (no --repo)"
audit --tar "$TMP_ROOT/differs.tar" --repo "$ROOT"
check "a unit that differs from the repo's fails with --repo" 1 \
	"FAIL units: /usr/lib/systemd/system/xkmsd.service differs from platform-image/recipes-security/xkmsd/files/xkmsd.service"
mk dropin.tar dropin
audit --tar "$TMP_ROOT/dropin.tar" --repo "$ROOT"
check "a drop-in for xkmsd.service fails with --repo" 1 \
	"FAIL units: /etc/systemd/system/xkmsd.service.d/override.conf line 2: [Service] User=: a drop-in changes xkmsd.service"
# Drop-ins are applied as systemd applies them, shared service.d/ ones too.
mk shared-root.tar shared-dropin=root
audit --tar "$TMP_ROOT/shared-root.tar"
check "a shared service.d drop-in setting User=root and NoNewPrivileges=no fails" 1 \
	"FAIL units: /etc/systemd/system/service.d/override.conf line 2: [Service] User=: a drop-in changes xkmsd.service" \
	"FAIL units: /etc/systemd/system/service.d/override.conf line 3: [Service] NoNewPrivileges=: a drop-in changes"
mk shared-comment.tar shared-dropin=comment
audit --tar "$TMP_ROOT/shared-comment.tar" --repo "$ROOT"
check "a shared drop-in holding a comment only passes" 0 "PASS units:" "1 drop-ins" "SUMMARY rootfs-audit: PASS"
mk shared-bad.tar shared-dropin=bad
audit --tar "$TMP_ROOT/shared-bad.tar"
check "a drop-in systemd cannot parse fails" 1 \
	"FAIL units: /etc/systemd/system/service.d/override.conf: line 2: neither a section nor an assignment"
mk shared-timeout.tar shared-dropin=timeout
audit --tar "$TMP_ROOT/shared-timeout.tar"
check "a drop-in setting a timeout is INFO" 0 \
	"INFO units: /etc/systemd/system/service.d/override.conf line 2: [Service] TimeoutStopFailureMode= applies" "PASS units:"
mk shared-vendor.tar shared-dropin=vendor
audit --tar "$TMP_ROOT/shared-vendor.tar"
check "a vendor service.d drop-in under /usr/lib fails" 1 \
	"FAIL units: /usr/lib/systemd/system/service.d/50-x.conf line 2: [Service] User=: a drop-in changes"
mk shared-masked.tar shared-dropin=masked
audit --tar "$TMP_ROOT/shared-masked.tar"
check "a drop-in masked by a /dev/null link of its name is not applied" 0 "PASS units:" "0 drop-ins"
mk shared-hidden.tar shared-dropin=hidden
audit --tar "$TMP_ROOT/shared-hidden.tar"
check "a drop-in hidden by a same-named one in /etc is not applied" 0 "PASS units:" "1 drop-ins"
mk shared-specific.tar shared-dropin=specific
audit --tar "$TMP_ROOT/shared-specific.tar"
check "a name-specific drop-in under /usr/lib is not hidden by a type-wide one of its name in /etc" 1 \
	"FAIL units: /usr/lib/systemd/system/xkmsd.service.d/override.conf line 2: [Service] User=: a drop-in changes" \
	"FAIL units: /usr/lib/systemd/system/xkmsd.service.d/override.conf line 3: [Service] NoNewPrivileges=: a drop-in changes"
mk alias-dropin.tar shared-dropin=alias
audit --tar "$TMP_ROOT/alias-dropin.tar"
check "a drop-in for an alias of xkmsd.service fails" 1 \
	"FAIL units: /etc/systemd/system/xkms.service.d/override.conf line 2: [Service] User=: a drop-in changes"
mk alias-collision.tar shared-dropin=alias-collision
audit --tar "$TMP_ROOT/alias-collision.tar"
check "a same-named drop-in under another name of the unit is audited too" 1 \
	"FAIL units: /etc/systemd/system/xkms.service.d/override.conf line 2: [Service] User=: a drop-in changes"
mk fragment-link.tar shared-dropin=fragment-link
audit --tar "$TMP_ROOT/fragment-link.tar"
check "drop-ins of the name the unit file links to apply" 1 \
	"FAIL units: /usr/lib/systemd/system/xkmsd-.service.d/override.conf line 2: [Service] User=: a drop-in changes"
mk run-unit.tar run-unit
audit --tar "$TMP_ROOT/run-unit.tar" --repo "$ROOT"
check "a unit in /run/systemd/system takes precedence and is compared" 1 \
	"FAIL units: /run/systemd/system/xkmsd.service differs from platform-image/recipes-security/xkmsd/files/xkmsd.service"
mk vendor-wants.tar vendor-wants
audit --tar "$TMP_ROOT/vendor-wants.tar"
check "xkmsd.service enabled by a link under /usr/lib fails while the recipe says disable" 1 \
	"FAIL units: xkmsd.service is enabled (/usr/lib/systemd/system/multi-user.target.wants/xkmsd.service)"
# The development xkmsd profile: required under --profile debug, whatever
# xkmsd_git.bb's SYSTEMD_AUTO_ENABLE says; a FAIL on a production image.
DEVP="the debug profile runs the development profile"
DEVD="/usr/lib/systemd/system/xkmsd.service.d/50-xkmsd-dev.conf"
mkdebug dev.tar
audit --tar "$TMP_ROOT/dev.tar" --profile debug --repo "$ROOT"
check "a debug rootfs with the development profile passes" 0 \
	"INFO units: $DEVD starts xkmsd.service on /etc/xkms/xkmsd-dev.yaml (development profile)" \
	"PASS units:" "SUMMARY rootfs-audit: PASS"
mk dev-noenable.tar dev-profile=enable
audit --tar "$TMP_ROOT/dev-noenable.tar" --profile debug
check "a debug rootfs whose xkmsd.service is not enabled fails" 1 \
	"FAIL units: xkmsd.service is not enabled (no etc/systemd/system/*.wants/ link); $DEVP"
mk dev-noconfig.tar dev-profile=config
audit --tar "$TMP_ROOT/dev-noconfig.tar" --profile debug
check "a debug rootfs without the development configuration fails" 1 \
	"FAIL units: no /etc/xkms/xkmsd-dev.yaml regular file: the debug image runs xkmsd on it; $DEVP"
for part in provision noexec; do
	mk "dev-$part.tar" "dev-profile=$part"
	audit --tar "$TMP_ROOT/dev-$part.tar" --profile debug
	check "a debug rootfs without an executable provisioning step ($part) fails" 1 \
		"FAIL units: no /usr/libexec/xkmsd-dev-provision executable regular file: the debug image runs it before xkmsd; $DEVP"
done
# The provisioning step is what the development recipe installs, root-owned
# 0755 (the xkmsd user runs it), and its path is held like xkmsd's own: a
# writable step, parent directory or link target fails.
DEVH="FAIL units: /usr/libexec/xkmsd-dev-provision is uid"
DEVR="not root-owned 0755 as platform-image/recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb installs it"
mk dev-h0700.tar dev-profile dev-helper=0700
audit --tar "$TMP_ROOT/dev-h0700.tar" --profile debug
check "a debug rootfs whose provisioning step is root-only 0700 fails" 1 \
	"$DEVH 0 mode 0700, $DEVR"
mk dev-hgw.tar dev-profile dev-helper=gw
audit --tar "$TMP_ROOT/dev-hgw.tar" --profile debug
check "a debug rootfs whose provisioning step is group-writable fails" 1 \
	"$DEVH 0 mode 0775, $DEVR" \
	"FAIL xkmsd-perms: /usr/libexec/xkmsd-dev-provision writable by others than root: group-writable (gid 999)"
mk dev-how.tar dev-profile dev-helper=ow
audit --tar "$TMP_ROOT/dev-how.tar" --profile debug
check "a debug rootfs whose provisioning step is world-writable fails" 1 \
	"$DEVH 0 mode 0757, $DEVR" \
	"FAIL xkmsd-perms: /usr/libexec/xkmsd-dev-provision writable by others than root: world-writable"
mk dev-huid.tar dev-profile dev-helper=uid
audit --tar "$TMP_ROOT/dev-huid.tar" --profile debug
check "a debug rootfs whose provisioning step xkmsd owns fails" 1 \
	"$DEVH 999 mode 0755, $DEVR" \
	"FAIL xkmsd-perms: /usr/libexec/xkmsd-dev-provision writable by others than root: owned by uid 999"
mk dev-hpdir.tar dev-profile dev-helper=pdir
audit --tar "$TMP_ROOT/dev-hpdir.tar" --profile debug
check "a debug rootfs whose provisioning step is in a directory xkmsd can write fails" 1 \
	"FAIL xkmsd-perms: /usr/libexec writable by others than root: group-writable (gid 999)"
mk dev-hlink.tar dev-profile dev-helper=link
audit --tar "$TMP_ROOT/dev-hlink.tar" --profile debug
check "a debug rootfs whose provisioning step links to a file xkmsd can write fails" 1 \
	"FAIL xkmsd-perms: /usr/share/xkms-dev/provision writable by others than root: group-writable (gid 999)"
mk dev-hlinkok.tar dev-profile dev-helper=linkok
audit --tar "$TMP_ROOT/dev-hlinkok.tar" --profile debug
check "a debug rootfs whose provisioning step links to a root-only 0755 file passes" 0 \
	"PASS units:" "PASS xkmsd-perms:" "SUMMARY rootfs-audit: PASS"
mk dev-nodropin.tar dev-profile=dropin
audit --tar "$TMP_ROOT/dev-nodropin.tar" --profile debug
check "a debug rootfs without the development drop-in fails" 1 \
	"FAIL units: no 50-xkmsd-dev.conf drop-in that starts xkmsd.service on /etc/xkms/xkmsd-dev.yaml; $DEVP"
mk dev-extra.tar dev-profile=extra
audit --tar "$TMP_ROOT/dev-extra.tar" --profile debug
check "a development drop-in that sets one more line fails" 1 \
	"FAIL units: $DEVD line 9: [Service] User=: a drop-in changes xkmsd.service" \
	"FAIL units: no 50-xkmsd-dev.conf drop-in that starts xkmsd.service"
audit --tar "$TMP_ROOT/dev.tar"
check "the development profile on a production rootfs fails" 1 \
	"FAIL units: /etc/xkms/xkmsd-dev.yaml is the development configuration: never on a production image" \
	"FAIL units: /usr/libexec/xkmsd-dev-provision is the development provisioning step: never on a production image" \
	"FAIL units: xkmsd.service is enabled (/etc/systemd/system/multi-user.target.wants/xkmsd.service)$DIS" \
	"FAIL units: $DEVD line 6: [Service] ExecStart=: a drop-in changes xkmsd.service"
# On a production image anything at /etc/xkms/xkmsd-dev.yaml fails, whether
# it resolves or not: a dangling link, a link loop, /etc/xkms a dangling link.
DEVC="FAIL units: /etc/xkms/xkmsd-dev.yaml is the development configuration: never on a production image"
mk dev-dangling.tar dev-config=dangling
audit --tar "$TMP_ROOT/dev-dangling.tar"
check "a dangling xkmsd-dev.yaml link on a production rootfs fails" 1 \
	"$DEVC (/usr/share is not in the archive)"
# The development drop-in is the recipe's file at its one path: the same
# name and content anywhere else is an ordinary drop-in.
for where in shared:/usr/lib/systemd/system/service.d etc:/etc/systemd/system/xkmsd.service.d; do
	mk "dev-${where%%:*}.tar" "dev-profile=${where%%:*}"
	audit --tar "$TMP_ROOT/dev-${where%%:*}.tar" --profile debug
	check "a debug rootfs with the development drop-in in ${where#*:} fails" 1 \
		"FAIL units: ${where#*:}/50-xkmsd-dev.conf line 6: [Service] ExecStart=: a drop-in changes xkmsd.service" \
		"FAIL units: no 50-xkmsd-dev.conf drop-in that starts xkmsd.service on /etc/xkms/xkmsd-dev.yaml; $DEVP"
done
mk dev-loop.tar dev-config=loop
audit --tar "$TMP_ROOT/dev-loop.tar"
check "an xkmsd-dev.yaml link loop on a production rootfs fails" 1 \
	"$DEVC (/etc/xkms/xkmsd-dev.yaml: more than 40 symbolic links (a loop))"
mk dev-dirlink.tar dev-config=dirlink
audit --tar "$TMP_ROOT/dev-dirlink.tar"
check "/etc/xkms a dangling link on a production rootfs fails the development configuration" 1 \
	"$DEVC (/usr/share is not in the archive)"

# i. xkmsd permissions.
mk xkmsd-writable.tar xkmsd-writable
audit --tar "$TMP_ROOT/xkmsd-writable.tar"
check "/etc/xkms writable by its group fails" 1 \
	"FAIL xkmsd-perms: /etc/xkms writable by others than root: group-writable (gid 999)"
mk no-xkmsd.tar no-xkmsd
audit --tar "$TMP_ROOT/no-xkmsd.tar"
check "no /usr/bin/xkmsd fails" 1 "FAIL xkmsd-perms: /usr/bin/xkmsd is not in the archive"
# Links under /etc/xkms are followed inside the archive; the target and every
# directory and link on the way are held to the same rule.
mk xkms-daemon.tar xkms-link=daemon
audit --tar "$TMP_ROOT/xkms-daemon.tar"
check "an /etc/xkms link to a daemon-owned file fails" 1 \
	"FAIL xkmsd-perms: /var/lib/xkms writable by others than root: owned by uid 999" \
	"FAIL xkmsd-perms: /var/lib/xkms/config.yaml writable by others than root: owned by uid 999"
mk xkms-dangling.tar xkms-link=dangling
audit --tar "$TMP_ROOT/xkms-dangling.tar"
check "a dangling /etc/xkms link fails" 1 \
	"FAIL xkmsd-perms: /etc/xkms/xkmsd.yaml: /var/lib/xkms/gone.yaml is not in the archive"
mk xkms-loop.tar xkms-link=loop
audit --tar "$TMP_ROOT/xkms-loop.tar"
check "an /etc/xkms link loop fails" 1 "more than 40 symbolic links (a loop)"
mk xkms-dir.tar xkms-link=dir
audit --tar "$TMP_ROOT/xkms-dir.tar"
check "a file under a directory an /etc/xkms link points to is checked" 1 \
	"FAIL xkmsd-perms: /usr/share/xkms-conf/policy.yaml writable by others than root: owned by uid 999"
mk xkms-noroot.tar xkms-link=noroot
audit --tar "$TMP_ROOT/xkms-noroot.tar"
check "an archive without its root entry fails the xkmsd check" 1 \
	"FAIL xkmsd-perms: the archive has no entry for its root directory"
mk xkms-root.tar xkms-link=root
audit --tar "$TMP_ROOT/xkms-root.tar"
check "an /etc/xkms link chain to a root-owned 0644 file passes" 0 "PASS xkmsd-perms:" "SUMMARY rootfs-audit: PASS"

# Compressed inputs.
for z in gz xz bz2; do
	mk "clean.tar.$z"
	audit --tar "$TMP_ROOT/clean.tar.$z" --repo "$ROOT"
	check "a .tar.$z input is read" 0 "SUMMARY rootfs-audit: PASS"
done
mk gdb.tar.gz tool=usr/bin/gdb
audit --tar "$TMP_ROOT/gdb.tar.gz"
check "a .tar.gz mutant fails as the .tar does" 1 "FAIL debug-tools: /usr/bin/gdb"

# .tar.zst goes through zstd -dc: a shim that cats its last operand stands in.
mk clean.tar.zst
mkdir -p "$TMP_ROOT/zbin" "$TMP_ROOT/nobin"
# shellcheck disable=SC2016 # the shim's own variables, expanded when it runs
printf '#!/bin/sh\nfor a; do f=$a; done\nexec cat -- "$f"\n' >"$TMP_ROOT/zbin/zstd"
chmod +x "$TMP_ROOT/zbin/zstd"
run env PATH="$TMP_ROOT/zbin:$PATH" python3 "$AUD" --tar "$TMP_ROOT/clean.tar.zst"
check "a .tar.zst input is piped through zstd -dc" 0 "SUMMARY rootfs-audit: PASS"
PY=$(command -v python3)
run env PATH="$TMP_ROOT/nobin" "$PY" "$AUD" --tar "$TMP_ROOT/clean.tar.zst"
check "a .tar.zst input without zstd on PATH exits 2 naming it" 2 "zstd is not on PATH"

# Usage errors and unreadable input.
audit
check "no --tar is a usage error" 2 "--tar"
audit --tar "$TMP_ROOT/clean.tar" --profile staging
check "an unknown profile is a usage error" 2 "invalid choice"
audit --tar "$TMP_ROOT/missing.tar"
check "a missing archive exits 2" 2 "missing.tar: not a readable file"
printf 'not a tar archive\n' >"$TMP_ROOT/junk.tar"
audit --tar "$TMP_ROOT/junk.tar"
check "a file that is not a tar archive exits 2" 2 "not a readable tar archive"
python3 -c 'import sys, tarfile; tarfile.open(sys.argv[1], "w").close()' "$TMP_ROOT/empty.tar"
audit --tar "$TMP_ROOT/empty.tar"
check "an archive with no member exits 2" 2 "the archive has no member"
audit --tar "$TMP_ROOT/clean.tar" --repo "$TMP_ROOT/nobin"
check "a --repo without the xkmsd unit exits 2" 2 "no platform-image/recipes-security/xkmsd/files/xkmsd.service"
mkdir -p "$TMP_ROOT/repo-norecipe/${UNIT_REL%/*}"
cp "$UNIT" "$TMP_ROOT/repo-norecipe/$UNIT_REL"
audit --tar "$TMP_ROOT/clean.tar" --repo "$TMP_ROOT/repo-norecipe"
check "a --repo without the xkmsd recipe exits 2" 2 "cannot read the xkmsd recipe"
repo_with "$TMP_ROOT/repo-odd" maybe
audit --tar "$TMP_ROOT/clean.tar" --repo "$TMP_ROOT/repo-odd"
check "a recipe SYSTEMD_AUTO_ENABLE neither enable nor disable exits 2" 2 \
	"SYSTEMD_AUTO_ENABLE \"maybe\" is neither enable nor disable"
run python3 "$AUD" --help
check "--help prints the usage" 0 "usage: platform-image-rootfs-audit.py"

finish

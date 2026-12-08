#!/usr/bin/env bash
# scripts/image-proxy-leak-check.sh: fail when an image keeps a proxy address
# (issue #580). A build reaches the runner's package caches only through a
# BuildKit secret, which no layer, history entry or config keeps; a build
# argument, ENV or LABEL would record the private address in the image, and
# the project keeps internal addresses out of everything it may publish.
#
# It reads the image's history (each entry's command) and its config
# (Config.Env, Config.Labels, the rest of Config, and ContainerConfig where
# the daemon still reports it) and fails on any of:
#   - the value of APT_PROXY, DEVCACHE_APT_PROXY, DEVCACHE_GOPROXY or
#     GO_BUILD_PROXY from the environment, when set (and, for a URL, its
#     host:port);
#   - an RFC 1918 address;
#   - a host under .internal or .lan.
# It names only the field (history entry N, Config.Env, ...), never the value.
#
#   usage: scripts/image-proxy-leak-check.sh IMAGE
# Exit 0 clean, 1 a leak or an image it cannot read, 2 usage.
set -euo pipefail

if [ $# -ne 1 ] || [ -z "$1" ]; then
	echo "usage: scripts/image-proxy-leak-check.sh IMAGE" >&2
	exit 2
fi
image=$1

if ! history=$(docker image history --no-trunc --format '{{json .CreatedBy}}' "$image" 2>/dev/null); then
	echo "image-proxy-leak-check: cannot read the image history" >&2
	exit 1
fi
if ! inspect=$(docker image inspect "$image" 2>/dev/null); then
	echo "image-proxy-leak-check: cannot inspect the image" >&2
	exit 1
fi

LEAK_HISTORY=$history LEAK_INSPECT=$inspect exec python3 -I -c '
import json, os, re, sys
from urllib.parse import urlsplit

octet = r"(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
private = re.compile(r"(^|[^0-9.])(10\." + octet + r"|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\." + octet + r"\." + octet + r"([^0-9]|$)")
lanhost = re.compile(r"(^|[^A-Za-z0-9.-])[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.(internal|lan)\.?([^A-Za-z0-9-]|$)", re.I)

needles = set()
for var in ("APT_PROXY", "DEVCACHE_APT_PROXY", "DEVCACHE_GOPROXY", "GO_BUILD_PROXY"):
    value = os.environ.get(var, "").strip()
    if not value:
        continue
    needles.add(value)
    needles.add(value.rstrip("/"))
    if var != "GO_BUILD_PROXY":
        try:
            netloc = urlsplit(value).netloc.rsplit("@", 1)[-1]
        except ValueError:
            netloc = ""
        if netloc:
            needles.add(netloc)
needles.discard("")

def leaks(text):
    if private.search(text) or lanhost.search(text):
        return True
    return any(n in text for n in needles)

fields = []
for n, line in enumerate(os.environ["LEAK_HISTORY"].splitlines(), 1):
    line = line.strip()
    if not line:
        continue
    try:
        text = json.loads(line)
    except ValueError:
        text = line
    fields.append(("history entry %d" % n, str(text)))

try:
    images = json.loads(os.environ["LEAK_INSPECT"] or "[]")
except ValueError:
    print("image-proxy-leak-check: the image inspection is not JSON", file=sys.stderr)
    sys.exit(1)
if isinstance(images, dict):
    images = [images]
for img in images:
    config = dict(img.get("Config") or {})
    fields.append(("Config.Env", json.dumps(config.pop("Env", None), ensure_ascii=False)))
    fields.append(("Config.Labels", json.dumps(config.pop("Labels", None), ensure_ascii=False)))
    fields.append(("Config", json.dumps(config, ensure_ascii=False)))
    if img.get("ContainerConfig"):
        fields.append(("ContainerConfig", json.dumps(img["ContainerConfig"], ensure_ascii=False)))

status = 0
for name, text in fields:
    if leaks(text):
        print("image-proxy-leak-check: %s carries a proxy or private address" % name, file=sys.stderr)
        status = 1
if status == 0:
    print("image-proxy-leak-check: no proxy or private address in the history or config")
sys.exit(status)
'

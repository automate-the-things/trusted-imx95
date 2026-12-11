#!/usr/bin/env bash
# Run a command in the toolchain image against a copy of the checkout: scripts/in-toolchain-image.sh <image> <command...>.
# v8 (ci-template v1.85.3): a pr or mq cache volume that is nearly empty (under SEED_MIN_KIB, 512 MiB, and under a quarter of main's) is seeded from main's, not only an empty one.
# The container drops every capability, has no network unless IN_IMAGE_NETWORK=bridge, and gets the job's CPU and memory bounds; caches live in named volumes per trust class (CI_CACHE=off mounts none).
# A trusted run accepts <image> only as an image ID (sha256:<64 hex>). The container is named <CI_STACK_PREFIX>tc-<pid>-<random> and runs as IN_IMAGE_UID (default 10001).
# in-toolchain-template: v7 (ci-template v1.85.0): CI_CACHE_CLASS is pr, mq or main, and a pr or mq volume still empty is seeded once from main's (read-only);
# CI_GO_CACHE_DIR (a GitHub-hosted job's restored Actions cache) binds <dir>/gobuild, <dir>/golangci and, on a bridge stage, <dir>/gomod in place of the volumes.
set -euo pipefail

# v8: the size under which a pr or mq cache volume counts as nearly empty.
SEED_MIN_KIB=524288

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <image> <command...>" >&2
  exit 2
fi
image=$1
shift
# A trusted run starts its containers by image ID (above).
case ${GITHUB_EVENT_NAME:-} in
  '' | pull_request | pull_request_target) ;;
  *)
    if ! [[ $image =~ ^sha256:[0-9a-f]{64}$ ]]; then
      echo "in-toolchain-image: a trusted run ($GITHUB_EVENT_NAME) starts containers by image ID (sha256:...), never by a tag: $image" >&2
      exit 2
    fi
    ;;
esac
network=${IN_IMAGE_NETWORK:-none}
case $network in
  none | bridge) ;;
  *) echo "IN_IMAGE_NETWORK must be none or bridge: $network" >&2; exit 2 ;;
esac

uid=${IN_IMAGE_UID:-10001}
case $uid in
  "" | 0 | *[!0-9]*) echo "IN_IMAGE_UID must be a non-root numeric uid: $uid" >&2; exit 2 ;;
esac
prefix=${CI_STACK_PREFIX:-$(basename "$PWD")-ci-}
name="${prefix}tc-$$-${RANDOM}"
cache=${CI_CACHE:-on}
case $cache in
  on | off) ;;
  *) echo "CI_CACHE must be on or off: $cache" >&2; exit 2 ;;
esac
class=${CI_CACHE_CLASS:-pr}
case $class in
  pr | mq | main) ;;
  *) echo "CI_CACHE_CLASS must be pr, mq or main: $class" >&2; exit 2 ;;
esac
cpus=${IN_IMAGE_CPUS:-}
if [ -z "$cpus" ]; then
  quota=max period=100000
  if [ -r /sys/fs/cgroup/cpu.max ]; then read -r quota period < /sys/fs/cgroup/cpu.max; fi
  case $quota in
    max | "" | *[!0-9]*) cpus=$(nproc) ;;
    *) cpus=$(((quota + period - 1) / period)) ;;
  esac
fi
case $cpus in
  "" | 0 | *[!0-9]*) echo "IN_IMAGE_CPUS must be a positive integer: $cpus" >&2; exit 2 ;;
esac
memory=${IN_IMAGE_MEMORY:-}
if [ -z "$memory" ]; then
  limit=max
  if [ -r /sys/fs/cgroup/memory.max ]; then read -r limit < /sys/fs/cgroup/memory.max; fi
  case $limit in
    max | "" | *[!0-9]*) memory=8g ;;
    *) memory=$limit ;;
  esac
fi
if ! [[ $memory =~ ^[1-9][0-9]*[mg]?$ ]]; then
  echo "IN_IMAGE_MEMORY must be a size in bytes, m or g, e.g. 16g: $memory" >&2
  exit 2
fi
scratch=${IN_IMAGE_SCRATCH:-/var/tmp}
case $scratch in
  /*) ;;
  *) echo "IN_IMAGE_SCRATCH must be an absolute path: $scratch" >&2; exit 2 ;;
esac
args=(
  --name "$name"
  --cpus "$cpus"
  --env GOMAXPROCS="$cpus"
  --env GOFLAGS="-p=$cpus"
  --init
  --cap-drop ALL
  --security-opt no-new-privileges:true
  --pids-limit 4096
  --memory "$memory"
  --memory-swap "$memory"
  --ulimit memlock=67108864:67108864
  --ulimit core=1048576:1048576
  --ulimit nofile=65536:65536
  --tmpfs "/tmp:rw,exec,nosuid,nodev,size=3g,mode=1777"
  # Go's build and link scratch on disk, not the tmpfs (v4, above).
  -v "$scratch"
  --env TMPDIR="$scratch"
  --env GOTMPDIR="$scratch"
  --network "$network"
  --user "$uid:$uid"
  --workdir /src
  --env HOME=/tmp
  --env CI="${CI:-}"
)
modcache=/tmp/gomodcache
if [ "$cache" = on ] && [ -n "${CI_GO_CACHE_DIR:-}" ]; then
  # v7: the hosted Actions cache directory, bound in place of the volumes.
  case $CI_GO_CACHE_DIR in
    /*) ;;
    *) echo "CI_GO_CACHE_DIR must be an absolute path: $CI_GO_CACHE_DIR" >&2; exit 2 ;;
  esac
  mkdir -p "$CI_GO_CACHE_DIR/gobuild" "$CI_GO_CACHE_DIR/golangci" "$CI_GO_CACHE_DIR/gomod"
  docker run --rm --network none --cap-drop ALL --cap-add CHOWN \
    --security-opt no-new-privileges:true --user 0:0 -v "$CI_GO_CACHE_DIR:/c" \
    "$image" chown -R "$uid:$uid" /c/gobuild /c/golangci /c/gomod >/dev/null
  args+=(
    -v "$CI_GO_CACHE_DIR/gobuild:/cache/gobuild" --env GOCACHE=/cache/gobuild
    -v "$CI_GO_CACHE_DIR/golangci:/cache/golangci" --env GOLANGCI_LINT_CACHE=/cache/golangci
  )
  if [ "$network" = bridge ]; then
    args+=(-v "$CI_GO_CACHE_DIR/gomod:/cache/gomod")
    modcache=/cache/gomod
  fi
elif [ "$cache" = on ]; then
  vols="${prefix}cache-${class}"
  main="${prefix}cache-main"
  # v8: a pr or mq volume that is empty or nearly empty (under SEED_MIN_KIB
  # and under a quarter of main's, by du -sk) starts from main's (read-only
  # here); main's is never mounted writable by another class.
  seed=
  if [ "$class" != main ]; then
    seed="for k in gobuild golangci gomod; do [ -d /m/\$k ] || continue; c=\$(du -sk /c/\$k 2>/dev/null | cut -f1); m=\$(du -sk /m/\$k 2>/dev/null | cut -f1); c=\${c:-0}; m=\${m:-0}; if [ -n \"\$(ls -A /c/\$k 2>/dev/null)\" ]; then [ \"\$c\" -lt $SEED_MIN_KIB ] && [ \$((c * 4)) -lt \"\$m\" ] || continue; fi; cp -a /m/\$k/. /c/\$k/ 2>/dev/null || true; done; "
  fi
  margs=()
  if [ -n "$seed" ]; then
    margs=(-v "$main-gobuild:/m/gobuild:ro" -v "$main-golangci:/m/golangci:ro" -v "$main-gomod:/m/gomod:ro")
  fi
  docker run --rm --network none --cap-drop ALL --cap-add CHOWN \
    --security-opt no-new-privileges:true --user 0:0 \
    -v "$vols-gobuild:/c/gobuild" -v "$vols-golangci:/c/golangci" -v "$vols-gomod:/c/gomod" "${margs[@]}" \
    "$image" sh -c "${seed}for d in /c/*; do [ \"\$(stat -c %u:%g \"\$d\")\" = $uid:$uid ] || chown -R $uid:$uid \"\$d\"; done" >/dev/null
  args+=(
    -v "$vols-gobuild:/cache/gobuild" --env GOCACHE=/cache/gobuild
    -v "$vols-golangci:/cache/golangci" --env GOLANGCI_LINT_CACHE=/cache/golangci
  )
  if [ "$network" = bridge ]; then
    args+=(-v "$vols-gomod:/cache/gomod")
    modcache=/cache/gomod
  fi
fi
if [ "$network" = bridge ]; then
  # The baked module cache is read-only to the run's user and holds only the
  # root module's build list; the nested modules deps-check walks fetch more.
  # Athens first when the runner sets DEVCACHE_GOPROXY (v4, above).
  args+=(--env "GOPROXY=${DEVCACHE_GOPROXY:+$DEVCACHE_GOPROXY|}https://proxy.golang.org" --env "GOMODCACHE=$modcache")
  # GOPRIVATE only: no forge credential enters the container (above).
  if [ -n "${GOPRIVATE:-}" ]; then args+=(--env GOPRIVATE); fi
  # Template v6 (ci-template v1.36): the Trivy database repositories a
  # self-hosted runner sets travel with the stage, so trivy fetches its
  # databases from the runner's mirror; none of them is a credential.
  for v in TRIVY_DB_REPOSITORY TRIVY_JAVA_DB_REPOSITORY TRIVY_INSECURE; do
    if [ -n "${!v:-}" ]; then args+=(--env "$v"); fi
  done
fi

cleanup() { docker rm -f -v "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

# A scratch directory the image lacks, or the run's user cannot write, fails
# the stage here by name, not later as a tool's ENOSPC or EACCES.
# shellcheck disable=SC2016 # expands in the container, not here
guard='[ -d "$TMPDIR" ] && [ -w "$TMPDIR" ] || { echo "in-toolchain-image: scratch directory $TMPDIR is missing or not writable" >&2; exit 2; }'
docker create "${args[@]}" "$image" sh -c "$guard; $*" >/dev/null
tree_tar() {
  case $(tar --version 2>/dev/null) in
    *"GNU tar"*) tar -C "$PWD" --owner="$uid" --group="$uid" --numeric-owner -cf - . ;;
    *)
      python3 -c '
import os, sys, tarfile
uid = int(sys.argv[1])
def own(t):
    t.uid = t.gid = uid
    t.uname = t.gname = ""
    return t
os.chdir(sys.argv[2])
with tarfile.open(fileobj=sys.stdout.buffer, mode="w|", format=tarfile.PAX_FORMAT) as tf:
    tf.add(".", filter=own)
' "$uid" "$PWD" ;;
  esac
}
tree_tar | docker cp -a - "$name:/src"
docker start -a "$name"

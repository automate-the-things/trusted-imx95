#!/usr/bin/env bash
# ci-image-cache.sh v5 (ci-template v1.77, 2026-12-02, owner order 21:45Z via
# the Tenant Agent): on github.com the cache is ghcr.io, under the repository:
# ghcr.io/<owner>/<repo>/toolchain:<hash>-main (lower case). publish runs only
# in toolchain-image.yml, on a push to main, and logs in with the workflow's
# GITHUB_TOKEN (packages: write), passed as GHCR_TOKEN; no other credential.
# pull resolves the tag to its digest through the registry API with the job's
# GITHUB_TOKEN (packages: read), pulls the image BY DIGEST and tags it as
# `make -s toolchain-image`, so `make docker-build-toolchain` builds nothing.
# A miss, an unreachable registry or no GHCR_TOKEN exits 1 and the job builds
# the image itself (the first pull request that changes the toolchain inputs).
# The token reaches docker and curl on stdin only, never a command line.
# Local hardening kept on top of the template (#19, Codex security P1s): the
# repository's own v3-v5 notes below predate the template's v3-v5 and hold
# for the forge path and for a trusted run's pull on github.com.
# ci-image-cache.sh v5 (2026-11-12, Codex security P1s on trusted-imx95 #19):
# v4 still resolved the shared daemon's tags at two points. The trusted pull
# read the registry digest from the RepoDigests of the tag it had just
# pulled, and another job could retag that in between. Publish tagged the
# built ID and then pushed the tag, which could be retagged before the push.
# Now a trusted run reads the tag's digest from the registry itself
# (`docker buildx imagetools inspect`, which asks the registry, not the
# daemon), pulls that digest and takes TOOLCHAIN_VERIFIED_ID from the
# by-digest reference. A digest reference cannot be retagged. Publish builds
# with `docker buildx build --output type=registry`, which pushes the build's
# own result. It then reads the registry's digest for the tag and fails
# unless that digest is the build's (its --metadata-file).
# Both need the runner's docker buildx CLI plugin; this runs on the runner
# host, not in the toolchain image. Without buildx a trusted pull falls back
# to the local build, and publish fails.
# ci-image-cache.sh v4 (2026-11-12, Codex security P1 on trusted-imx95 #19):
# checking the tag once left a race, because later steps resolved it again.
# The Makefile now records the image ID a trusted build settles on (the
# verified pull's, or its own build's) and `make -s toolchain-ref` prints it;
# publish tags and pushes that ID, never the local tag.
# ci-image-cache.sh v3 (2026-11-12, Codex security P1 on trusted-imx95 #19):
# pull request jobs share the runners' persistent Docker daemon and run their
# own Makefile with Docker access, so a pull request can tag any image with
# main's toolchain tag. A trusted run (GITHUB_EVENT_NAME set and not
# pull_request or pull_request_target) therefore never trusts a tag the
# daemon holds: pull always pulls from the registry, takes the registry's
# digest from the image's RepoDigests, pulls that digest, tags it, and
# exports its image ID to the job as TOOLCHAIN_VERIFIED_ID (GITHUB_ENV). The
# Makefile's docker-build-toolchain uses that ID on a trusted run while the
# daemon holds it, and otherwise rebuilds from source with no cache.
# test/ci_scripts_test.sh holds this. A pull request run, and a run outside
# CI, keep v2's behaviour.
# ci-image-cache.sh v2 (2026-11-08, Company Agent m2101 item 2): the
# namespace comes only from CI_IMAGE_NAMESPACE, the repository Actions
# variable; unset, the script stops.
# ci-image-cache.sh v1 (ci-template v1.30, fix 1 of the 72-hour CI evaluation):
# the toolchain image's registry cache. It ships beside ci.yml as
# scripts/ci-image-cache.sh.
#
#   ci-image-cache.sh pull                 before `make docker-build`: when the
#                                          daemon lacks the toolchain tag, pull it
#                                          from the forge registry and tag it locally
#   ci-image-cache.sh publish [make args]  on the release runner, on a push to main
#                                          only: build and push the toolchain image
#                                          when the registry lacks its tag
#
# The toolchain tag is `make -s toolchain-image`, <repo>-toolchain:<hash>, the
# hash of the Dockerfile, the tool pin file and every devcontainer module's
# go.mod and go.sum (ci-standard.md §9). The published name is
# <registry>/<namespace>/<repo>-toolchain:<hash>-main, so the image is built
# once per change to those files, by the release runner, and every other job
# and runner pulls it instead of building it. The registry is the forge's own,
# host[:port] from GITHUB_SERVER_URL, as in go-qrdb's scripts/ci-registry.sh;
# no address is written here. The namespace is CI_IMAGE_NAMESPACE, the
# repository Actions variable (v2: no default here), public for anonymous
# pull (ruling 217(4)); only the release
# runner writes there (rulings 169 and 173). On github.com both commands do
# nothing.
#
# pull exits 0 when the daemon holds the tag after it, and 1 otherwise; the
# caller runs `scripts/ci-image-cache.sh pull || true`, so a miss, an
# unreachable registry or a failed pull falls back to the local build, never to
# a red job. A pulled image keeps its digest in the log.
#
# publish reads the release runner's credential contract (ruling 173):
# RELEASE_REGISTRY, which must be this forge's registry, RELEASE_REGISTRY_USER
# and RELEASE_REGISTRY_TOKEN. No credential value is printed or put on a
# command line: docker reads the token on stdin, into a private DOCKER_CONFIG
# that is removed on exit. A pull logs in with nothing, through an empty
# DOCKER_CONFIG.
set -euo pipefail

die() { echo "ci-image-cache: $*" >&2; exit 1; }

# A trusted run is CI on any event but a pull request (v3, above).
case ${GITHUB_EVENT_NAME:-} in
  '' | pull_request | pull_request_target) trusted=0 ;;
  *) trusted=1 ;;
esac

# v5: the github.com path, ghcr.io under the repository. It exits; the forge
# path below never runs on github.com.
ghcr() {
  local local_tag repo path tag ref cfg tok digest
  local_tag=$(make -s toolchain-image) || die "make -s toolchain-image failed"
  case $local_tag in
    *:*) ;;
    *) die "make -s toolchain-image printed '$local_tag', not <name>:<tag>" ;;
  esac
  repo=${GITHUB_REPOSITORY:-}
  [ -n "$repo" ] || die "GITHUB_REPOSITORY is not set"
  path="$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')/toolchain"
  tag="${local_tag##*:}-main"
  ref="ghcr.io/$path:$tag"
  cfg=$(mktemp -d)
  trap 'rm -f "$cfg/config.json"; rmdir "$cfg" 2>/dev/null || true' EXIT
  case ${1:-} in
    pull)
      # Local hardening (v3, above): a trusted run never takes the daemon's
      # tag, which a pull request's job on a shared daemon can set.
      if [ "$trusted" = 0 ] && docker image inspect "$local_tag" >/dev/null 2>&1; then
        echo "ci-image-cache: the daemon holds $local_tag; no pull"
        exit 0
      fi
      if [ -z "${GHCR_TOKEN:-}" ]; then
        echo "ci-image-cache: no GHCR_TOKEN (the job's GITHUB_TOKEN); the job builds $local_tag"
        exit 1
      fi
      # The registry's pull token for this path, from the job token on stdin.
      tok=$(printf 'user = "x-access-token:%s"\n' "$GHCR_TOKEN" \
        | curl -fsS --max-time 20 -K - "https://ghcr.io/token?scope=repository:$path:pull" 2>/dev/null \
        | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p') || tok=''
      if [ -z "$tok" ]; then
        echo "ci-image-cache: ghcr.io gave no pull token for $path; the job builds $local_tag"
        exit 1
      fi
      digest=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" \
        | curl -fsSI --max-time 20 -K - \
            -H 'Accept: application/vnd.oci.image.index.v1+json' \
            -H 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
            -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
            -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
            "https://ghcr.io/v2/$path/manifests/$tag" 2>/dev/null \
        | tr -d '\r' | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest:[[:space:]]*//p') || digest=''
      unset tok
      case $digest in
        sha256:[0-9a-f]*) [ ${#digest} = 71 ] || digest='' ;;
        *) digest='' ;;
      esac
      if [ -z "$digest" ]; then
        echo "ci-image-cache: $ref is not in ghcr.io (or the lookup failed); the job builds $local_tag"
        exit 1
      fi
      printf '%s' "$GHCR_TOKEN" | DOCKER_CONFIG=$cfg docker login ghcr.io -u x-access-token --password-stdin >/dev/null 2>&1 \
        || { echo "ci-image-cache: the ghcr.io login failed; the job builds $local_tag"; exit 1; }
      if ! DOCKER_CONFIG=$cfg docker pull -q "ghcr.io/$path@$digest" >/dev/null 2>&1; then
        echo "ci-image-cache: the pull of ghcr.io/$path@$digest failed; the job builds $local_tag"
        exit 1
      fi
      if [ "$trusted" = 1 ]; then
        # Local hardening (v3, v4, above): the ID is the by-digest
        # reference's, which no other job can retag. The job's build step
        # still runs on a trusted run, and the Makefile's
        # docker-build-toolchain records this ID for the job's containers
        # without a build.
        local id
        id=$(docker image inspect --format '{{.Id}}' "ghcr.io/$path@$digest" 2>/dev/null) && [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] \
          || { echo "ci-image-cache: ghcr.io/$path@$digest is not in the daemon after its pull; the job builds $local_tag"; exit 1; }
        docker tag "ghcr.io/$path@$digest" "$local_tag" || true
        if [ -n "${GITHUB_ENV:-}" ]; then echo "TOOLCHAIN_VERIFIED_ID=$id" >> "$GITHUB_ENV"; fi
        echo "ci-image-cache: pulled ghcr.io/$path@$digest ($tag) as $id"
        exit 0
      fi
      docker tag "ghcr.io/$path@$digest" "$local_tag"
      docker image rm "ghcr.io/$path@$digest" >/dev/null 2>&1 || true   # untags only
      echo "ci-image-cache: pulled ghcr.io/$path@$digest ($tag) as $local_tag"
      exit 0
      ;;
    publish)
      shift
      [ "${GITHUB_EVENT_NAME:-}" = push ] || [ "${GITHUB_EVENT_NAME:-}" = workflow_dispatch ] \
        || die "publish runs on a push to main or a dispatch on main only"
      [ "${GITHUB_REF:-}" = refs/heads/main ] || die "publish runs on main only"
      [ -n "${GHCR_TOKEN:-}" ] || die "GHCR_TOKEN is not set (toolchain-image.yml passes the workflow GITHUB_TOKEN)"
      printf '%s' "$GHCR_TOKEN" | DOCKER_CONFIG=$cfg docker login ghcr.io -u x-access-token --password-stdin >/dev/null
      if DOCKER_CONFIG=$cfg docker manifest inspect "$ref" >/dev/null 2>&1; then
        echo "ci-image-cache: ghcr.io holds $ref; nothing to publish"
        exit 0
      fi
      make docker-build-toolchain "$@"
      # Local hardening (#178): publish runs on a push or a dispatch, a
      # trusted run, so in-toolchain-image.sh starts its container by image ID
      # only, and the daemon's tag is one a pull request's job can move. The
      # image is the ID docker-build-toolchain recorded, read with `make -s
      # toolchain-ref`, never the tag. The archive trivy scans, the history
      # check and the pushed tag all name that ID.
      local id
      id=$(make -s toolchain-ref "$@") || die "make -s toolchain-ref failed; refusing the push"
      [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || die "make -s toolchain-ref printed '$id', not an image ID (sha256:<64 hex>); refusing the push"
      local tar=toolchain-image.tar
      docker save -o "$tar" "$id"
      if ! scripts/in-toolchain-image.sh "$id" \
          trivy image --input "$tar" --ignore-unfixed --skip-dirs /opt/go/mod --severity CRITICAL,HIGH --exit-code 1; then
        rm -f "$tar"
        die "trivy image found a fixed CRITICAL or HIGH vulnerability in $local_tag ($id); refusing the push"
      fi
      rm -f "$tar"
      scripts/ci-image-history.sh "$id" \
        || die "$local_tag ($id) carries a private address in its history or config; refusing the push"
      docker tag "$id" "$ref"
      DOCKER_CONFIG=$cfg docker push -q "$ref" >/dev/null
      digest=$(docker image inspect --format '{{index .RepoDigests 0}}' "$ref" 2>/dev/null || echo unknown)
      docker image rm "$ref" >/dev/null 2>&1 || true
      echo "ci-image-cache: published $local_tag as $digest"
      echo "::notice title=toolchain-image::$digest"
      exit 0
      ;;
    *)
      die "usage: ci-image-cache.sh pull | publish [make args]"
      ;;
  esac
}

case ${GITHUB_SERVER_URL:-} in
  '') echo "ci-image-cache: no forge on this host; nothing to do"; exit 0 ;;
  https://github.com) ghcr "$@" ;;
esac
host=${GITHUB_SERVER_URL#*://}
host=${host%%/*}
ns=${CI_IMAGE_NAMESPACE:-}
[ -n "$ns" ] || die "CI_IMAGE_NAMESPACE is not set (the repository Actions variable)"

local_tag=$(make -s toolchain-image) || die "make -s toolchain-image failed"
case $local_tag in
  *:*) ;;
  *) die "make -s toolchain-image printed '$local_tag', not <name>:<tag>" ;;
esac
remote="$host/$ns/$local_tag-main"

cfg=$(mktemp -d)
cleanup() { rm -rf "$cfg"; }
trap cleanup EXIT
# The private DOCKER_CONFIG still finds the user's CLI plugins (buildx),
# which the CLI looks up under it first.
plugins=${DOCKER_CONFIG:-${HOME:-/nonexistent}/.docker}/cli-plugins
if [ -d "$plugins" ]; then ln -s "$plugins" "$cfg/cli-plugins"; fi
repo=${remote%:*}

# registry_digest <ref>: the manifest digest the registry holds for <ref>,
# asked of the registry and never of the shared daemon (v5, above). Prints
# nothing and fails when it cannot be read.
registry_digest() {
  DOCKER_CONFIG=$cfg docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' 2>/dev/null \
    | jq -er '.digest | select(type == "string" and test("^sha256:[0-9a-f]{64}$"))' 2>/dev/null
}

case ${1:-} in
  pull)
    # A pull request may use a tag the daemon holds. A trusted run never does
    # (v3, above): the shared daemon lets a pull request's job tag any image.
    if [ "$trusted" = 0 ] && docker image inspect "$local_tag" >/dev/null 2>&1; then
      echo "ci-image-cache: the daemon holds $local_tag; no pull"
      exit 0
    fi
    if [ "$trusted" = 1 ]; then
      echo "ci-image-cache: a trusted run ($GITHUB_EVENT_NAME) never uses the daemon's $local_tag; pulling it by the registry's digest"
      # The digest from the registry (v5), then the pull of that digest. The
      # ID is the by-digest reference's, which no other job can retag.
      digest=$(registry_digest "$remote") \
        || { echo "ci-image-cache: the registry gave no digest for $remote (not there, unreachable, or no docker buildx); the job builds it"; exit 1; }
      DOCKER_CONFIG=$cfg docker pull -q "$repo@$digest" >/dev/null 2>&1 \
        || { echo "ci-image-cache: the pull of $repo@$digest failed; the job builds it"; exit 1; }
      id=$(docker image inspect --format '{{.Id}}' "$repo@$digest" 2>/dev/null) && [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || { echo "ci-image-cache: $repo@$digest is not in the daemon after its pull; the job builds it"; exit 1; }
      # The tag is for people only. Nothing in a trusted job reads it, because
      # the Makefile's docker-build-toolchain records this ID for the job's
      # containers (v4, above).
      docker tag "$repo@$digest" "$local_tag" || true
      if [ -n "${GITHUB_ENV:-}" ]; then echo "TOOLCHAIN_VERIFIED_ID=$id" >> "$GITHUB_ENV"; fi
      echo "ci-image-cache: pulled $repo@$digest as $id"
      exit 0
    fi
    if ! DOCKER_CONFIG=$cfg docker pull -q "$remote" >/dev/null 2>&1; then
      echo "ci-image-cache: $remote is not in the registry (or the pull failed); the job builds it"
      exit 1
    fi
    # For the log only: the RepoDigests entry of this repository.
    digest=unknown
    while IFS= read -r d; do
      case $d in "$repo"@sha256:*) digest=${d#"$repo"@}; break ;; esac
    done < <(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$remote" 2>/dev/null || true)
    docker tag "$remote" "$local_tag"
    docker image rm "$remote" >/dev/null 2>&1 || true   # untags only; $local_tag keeps the image
    echo "ci-image-cache: pulled $repo@$digest as $local_tag"
    ;;
  publish)
    shift
    [ "${GITHUB_EVENT_NAME:-}" = push ] && [ "${GITHUB_REF:-}" = refs/heads/main ] \
      || die "publish runs on a push to main only"
    [ -n "${RELEASE_REGISTRY_USER:-}" ] || die "RELEASE_REGISTRY_USER is not set (the release runner's env file exports it)"
    [ -n "${RELEASE_REGISTRY_TOKEN:-}" ] || die "RELEASE_REGISTRY_TOKEN is not set (the release runner's env file exports it)"
    [ "${RELEASE_REGISTRY:-$host}" = "$host" ] || die "RELEASE_REGISTRY is not this forge's registry; refusing the push"
    DOCKER_CONFIG=$cfg docker buildx version >/dev/null 2>&1 \
      || die "publish needs the runner's docker buildx CLI plugin (v5, above)"
    if registry_digest "$remote" >/dev/null; then
      echo "ci-image-cache: the registry holds $remote; nothing to publish"
      exit 0
    fi
    # The Makefile names the Dockerfile; the make args reach it as they did.
    # shellcheck disable=SC2016 # $(DOCKERFILE) is make's, expanded by make
    dockerfile=$(make -s --no-print-directory --eval 'ci-image-cache-dockerfile: ; @echo $(DOCKERFILE)' \
      ci-image-cache-dockerfile "$@") || die "make could not name the Dockerfile"
    [ -f "$dockerfile" ] || die "the Makefile's Dockerfile '$dockerfile' is not a file"
    # LOCAL CHANGE (#159, verify 16): nothing reaches the registry before the
    # image is checked. The build only loads the image into the daemon; its ID
    # (the config digest, which no other job can retag) is read from the
    # build's own --iidfile, ci-image-history.sh and trivy run on that ID, and
    # only then is the archive of it uploaded (below). The uploaded manifest's
    # config digest must be that ID, or publish fails and $remote is unwritten.
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    work=$(mktemp -d "$PWD/.ci-image-publish.XXXXXX")
    built_id=""
    # Best effort, on every exit: remove the image this job built, so a runner
    # keeps no image the job loaded. Only an ID that came from this build's
    # --iidfile is ever removed.
    cleanup() {
      if [ -n "$built_id" ]; then
        docker image rm -f "$built_id" >/dev/null 2>&1 || true
      fi
      rm -rf "$cfg" "$work"
    }
    DOCKER_CONFIG=$cfg docker buildx build --load --no-cache --provenance=false --sbom=false \
      --target toolchain --label "ci.reap.repository=${local_tag%%:*}" \
      -f "$dockerfile" --iidfile "$work/iid" . \
      || die "the build of $remote failed; nothing was pushed"
    id=$(cat "$work/iid" 2>/dev/null || true)
    [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] || die "the build recorded no image ID for $remote; nothing was pushed"
    built_id=$id
    docker image inspect "$id" >/dev/null 2>&1 || die "the built image $id is not in the daemon; nothing was pushed"
    "$here/ci-image-history.sh" "$id" \
      || die "the history check refused $id; nothing was pushed"
    docker save -o "$work/image.tar" "$id" || die "docker save of $id failed; nothing was pushed"
    # The archive is what is uploaded, so its own config must be the checked
    # ID: one image, and the sha256 of its config member is the ID.
    [ "$(tar -xOf "$work/image.tar" manifest.json 2>/dev/null | jq -r 'length' 2>/dev/null)" = 1 ] \
      || die "the saved archive of $id does not hold exactly one image; nothing was published under $remote"
    cfgpath=$(tar -xOf "$work/image.tar" manifest.json 2>/dev/null | jq -er '.[0].Config | select(type == "string")' 2>/dev/null) \
      || die "the saved archive of $id names no config; nothing was published under $remote"
    case $cfgpath in /* | *..*) die "the saved archive of $id names an unsafe config path; nothing was published under $remote" ;; esac
    archive_id=sha256:$(tar -xOf "$work/image.tar" "$cfgpath" 2>/dev/null | sha256sum | cut -c1-64)
    [ "$archive_id" = "$id" ] \
      || die "the saved archive's config is $archive_id, not the checked image $id; nothing was published under $remote"
    tarname=$(basename "$work")/image.tar
    "$here/in-toolchain-image.sh" "$id" \
      trivy image --input "$tarname" --ignore-unfixed --skip-dirs /opt/go/mod --severity CRITICAL,HIGH --exit-code 1 \
      || die "trivy refused $id; nothing was pushed"
    # The registry client: crane, pinned by exact version and SHA-256 and
    # failing closed on a mismatch. It runs on the host, never inside the image
    # under check, and is fetched before the login so no credential exists yet.
    crane_version=0.22.1
    crane_url=https://github.com/google/go-containerregistry/releases/download/v$crane_version/go-containerregistry_Linux_x86_64.tar.gz
    crane_sha256=0ab7a1d6932a213aed964ce97666c3077fe691c8606413674a8b3e0b9ec4cda0
    curl -fsSL --proto '=https' --tlsv1.2 --max-time 180 -o "$work/crane.tgz" "$crane_url" \
      || die "the download of the pinned registry client (crane $crane_version) failed; nothing was published under $remote"
    echo "$crane_sha256  $work/crane.tgz" | sha256sum -c - >/dev/null 2>&1 \
      || die "the SHA-256 of the registry client download is not the pinned one; nothing was published under $remote"
    mkdir -m 700 "$work/bin"
    tar -xzf "$work/crane.tgz" -C "$work/bin" crane \
      || die "the pinned registry client archive holds no crane; nothing was published under $remote"
    crane=$work/bin/crane
    printf '%s' "$RELEASE_REGISTRY_TOKEN" | DOCKER_CONFIG=$cfg docker login "$host" -u "$RELEASE_REGISTRY_USER" --password-stdin >/dev/null \
      || die "the registry login for $host failed; nothing was pushed"
    # LOCAL CHANGE (#159, verify 19): publish makes no `docker tag` and no
    # `docker push`; nothing of the shared daemon's tag namespace is on its
    # path. The checked artifact is the job-private archive saved above (in
    # the mode-700 work directory) and its config digest, read from the
    # archive itself, must be the checked ID. That archive is uploaded by a
    # pinned registry client that reads the file, not the daemon, to a staging
    # tag no other job can guess (it needs our credentials to write at all).
    # The staged manifest's config digest must be the checked ID. Only then is
    # $remote pointed at that manifest, by digest, on the registry side. The
    # staging tag stays in the registry: it can only ever hold checked content.
    staged="$repo:stage-${GITHUB_RUN_ID:-0}-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
    DOCKER_CONFIG=$cfg "$crane" push "$work/image.tar" "$staged" >/dev/null \
      || die "the upload of the checked archive failed; nothing was published under $remote"
    mdigest=$(registry_digest "$staged") \
      || die "the registry gave no digest for the staging tag; nothing was published under $remote"
    pushed=$(DOCKER_CONFIG=$cfg docker buildx imagetools inspect "$repo@$mdigest" --raw 2>/dev/null \
      | jq -er '.config.digest | select(type == "string" and test("^sha256:[0-9a-f]{64}$"))' 2>/dev/null) \
      || die "the staged manifest $mdigest has no config digest; nothing was published under $remote"
    [ "$pushed" = "$id" ] \
      || die "the staged manifest $mdigest has config $pushed, not the checked image $id; nothing was published under $remote"
    # LOCAL CHANGE (#159, verify 5; Codex round 5): the registry may accept the
    # promotion before imagetools reports success, and a lost response or a
    # cancel looks like a failure. Once $remote may be visible another job on
    # the shared daemon may pull it and record this same ID. The image is then
    # no longer this job's alone, so cleanup ownership is released BEFORE the
    # promotion starts: whether it succeeds, fails or is cancelled, the image
    # is left to the age-aware reaper. A failure before this point (build,
    # verify, upload) still removes the image. The
    # build above carries the Makefile's ci.reap.repository label (the local
    # toolchain repository), which is how the reaper finds this untagged image.
    # The publish-images job runs reap-stale-ci-stacks.sh in an `if: always()`
    # step after this one (v1.54), so the release daemon is reaped too.
    built_id=""
    DOCKER_CONFIG=$cfg docker buildx imagetools create --tag "$remote" "$repo@$mdigest" >/dev/null \
      || die "promoting $repo@$mdigest to $remote failed; nothing was published under $remote (the built image is left to the reaper)"
    echo "ci-image-cache: published $local_tag as $repo@$mdigest ($id, checked before the push, promoted by digest)"
    ;;
  *)
    die "usage: ci-image-cache.sh pull | publish [make args]"
    ;;
esac

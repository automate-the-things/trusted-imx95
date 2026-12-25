#!/usr/bin/env bash
# ci-image-cache.sh v8 (ci-template v1.85.3): takes the CI images from a
# registry, hands them to a run's other jobs, and publishes them from main.
#
# <family> is toolchain (the default) or it, the integration image. The local
# tag is what `make -s <family>-image` prints, <name>:<hash>, where the hash
# covers the image's inputs (scripts/image-tag.sh).
#
# On github.com the registry is ghcr.io, under the repository in lower case:
# ghcr.io/<owner>/<repo>/toolchain:<hash>-main, or .../ci-it:<hash>-main. Every
# event reads that one tag and only main writes it. The commands:
#   resolve [<family>]     print the digest reference of main's image for this
#                          content hash; needs no Docker daemon
#   pull [<family>]        put the image in the daemon under its local tag: from
#                          IMAGE_TAR when set, else from IMAGE_REF, else by
#                          looking main's tag up
#   save <family> <file>   write the daemon's image to <file> for the run's
#                          other jobs and print its image ID
#   hash [<family>]        print the content hash alone, without a trust-class
#                          suffix; needs no daemon and no network
#   publish [<family>] [make args]
#                          on a push to main or a dispatch on main: scan and
#                          push the image unless ghcr.io holds its tag. The
#                          toolchain image comes from `make
#                          docker-build-toolchain`; the integration image is
#                          the one the run built, never rebuilt
#
# On any other forge the registry is the forge's own, the host[:port] of
# GITHUB_SERVER_URL, and only the toolchain image is held there, as
# <registry>/<namespace>/<repo>-toolchain:<hash>-main. The commands:
#   pull                   put the toolchain image in the daemon, with no login
#   publish [make args]    on a push to main: build, check and push the
#                          toolchain image unless the registry holds its tag
#
# With no GITHUB_SERVER_URL (a run outside CI) every command does nothing.
#
# A trusted run is CI on any event but a pull request. Pull request jobs share
# the runners' persistent Docker daemon and run their own Makefile with Docker
# access, so a pull request can put any image under main's tag, at any moment.
# A trusted run therefore takes an image by registry digest, or by the builder's
# image ID, and never by a tag the daemon holds. It exports the image ID to the
# job, and the Makefile's `toolchain-ref` and `it-ref` print an ID, so the job's
# containers start by ID too.
#
# Every image that leaves the runner, by push or by `save`, first passes
# scripts/ci-image-history.sh: a workflow artifact of a public repository is a
# publication. A push also needs a clean `trivy image` scan.
#
# No credential is printed or put on a command line: docker and curl read it on
# stdin, and docker keeps it in a private DOCKER_CONFIG removed on exit.
#
# Environment:
#   GITHUB_SERVER_URL      selects github.com, another forge, or nothing
#   GITHUB_EVENT_NAME, GITHUB_REF   the event and ref that decide trust and
#                          whether publish may run
#   GITHUB_ENV             where a trusted pull writes TOOLCHAIN_VERIFIED_ID or
#                          IT_VERIFIED_ID
#   on github.com:
#   GITHUB_REPOSITORY      <owner>/<repo>
#   GHCR_TOKEN             the job's GITHUB_TOKEN: packages: read, or write to
#                          publish
#   CI_CACHE_CLASS         the trust class pr, mq or main (default: by event)
#   IMAGE_TAR, IMAGE_ID    the file `save` wrote and the image ID it printed
#   IMAGE_REF              the digest reference `resolve` printed
#   IT_VERIFIED_ID         the image `publish it` pushes (else IMAGE_ID)
#   TOOLCHAIN_VERIFIED_ID  the image that scans for `publish it` (else
#                          `make -s toolchain-ref`)
#   CI_PUBLISH_TRIES, CI_PUBLISH_WAIT   tries of a refused push (4) and the
#                          seconds between them (30)
#   on another forge:
#   CI_IMAGE_NAMESPACE     the registry namespace, a repository Actions
#                          variable; required
#   RELEASE_REGISTRY_USER, RELEASE_REGISTRY_TOKEN   the publish login
#   RELEASE_REGISTRY       when set, must be this forge's registry
#   GITHUB_RUN_ID          part of the staging tag's name
#
# Exit codes: 0 when the command did its work or had nothing to do; 1 on a miss,
# a failed pull or a refusal, with a message. After a failed pull the caller
# decides whether to build the image. A tool that fails where the script has no
# message of its own ends it with that tool's status.
#
# Local differences from the template:
#   - A trusted pull ignores the daemon's tag and exports the image ID, because
#     another job can move a tag between two steps.
#   - publish on github.com scans, checks and tags one image ID, for the same
#     reason.
#   - publish on another forge checks the built image before anything is
#     uploaded, uploads the checked archive with a pinned crane instead of
#     `docker push`, and points the trusted tag at it by digest, so the
#     registry holds only checked content and no daemon tag is on the path.
#   - Another forge's trusted pull and publish need the runner's docker buildx
#     plugin, which reads digests from the registry and not from the daemon.
#     Without it the pull fails and the job builds, and publish fails.
set -euo pipefail

die() { echo "ci-image-cache: $*" >&2; exit 1; }

# A trusted run is CI on any event but a pull request.
case ${GITHUB_EVENT_NAME:-} in
  '' | pull_request | pull_request_target) trusted=0 ;;
  *) trusted=1 ;;
esac

# The github.com path, ghcr.io under the repository, for both image families.
# It exits; the forge path below never runs on github.com.
#
# content_hash <family> <local tag>: the CONTENT hash alone, `make -s
# <family>-hash` when a tracked Makefile or *.mk defines that target, else the
# tag of the local name. A repository whose local tag carries more than the hash
# (a trust-class suffix, `<hash>-pr`) defines <family>-hash, so every event
# class looks up the very tag main published, `<hash>-main`.
content_hash() {
  local fam=$1 local_tag=$2 h mk
  mapfile -t mk < <(git ls-files -- Makefile '*.mk' 2>/dev/null)
  if [ "${#mk[@]}" -gt 0 ] && grep -qE "^$fam-hash[[:space:]]*:([^=]|$)" "${mk[@]}"; then
    h=$(make -s "$fam-hash") || die "make -s $fam-hash failed"
  else
    h=${local_tag##*:}
  fi
  [[ $h =~ ^[A-Za-z0-9_.-]{1,100}$ ]] || die "the $fam content hash '$h' is not a tag"
  printf '%s' "$h"
}

# The digest of ghcr.io/$path:$tag, read-only, with the job token on stdin.
# Prints sha256:<64 hex> and returns 0, or prints nothing and returns 1.
ghcr_digest() {
  local path=$1 tag=$2 tok digest
  [ -n "${GHCR_TOKEN:-}" ] || return 1
  tok=$(printf 'user = "x-access-token:%s"\n' "$GHCR_TOKEN" \
    | curl -fsS --max-time 20 -K - "https://ghcr.io/token?scope=repository:$path:pull" 2>/dev/null \
    | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p') || tok=''
  [ -n "$tok" ] || return 1
  digest=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" \
    | curl -fsSI --max-time 20 -K - \
        -H 'Accept: application/vnd.oci.image.index.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
        -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
        "https://ghcr.io/v2/$path/manifests/$tag" 2>/dev/null \
    | tr -d '\r' | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest:[[:space:]]*//p') || digest=''
  unset tok
  [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$digest"
}
ghcr() {
  local cmd=${1:-} fam=toolchain local_tag repo path hash tag ref digest want got try
  [ $# -gt 0 ] && shift
  case ${1:-} in toolchain|it) fam=$1; shift ;; esac
  local_tag=$(make -s "$fam-image") || die "make -s $fam-image failed"
  case $local_tag in
    *:*) ;;
    *) die "make -s $fam-image printed '$local_tag', not <name>:<tag>" ;;
  esac
  repo=${GITHUB_REPOSITORY:-}
  [ -n "$repo" ] || die "GITHUB_REPOSITORY is not set"
  path="$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')/$([ "$fam" = it ] && echo ci-it || echo toolchain)"
  hash=$(content_hash "$fam" "$local_tag") || exit 1
  # The ONE tag every event class reads, and only main writes.
  tag="$hash-main"
  ref="ghcr.io/$path:$tag"
  cfg=$(mktemp -d)
  trap 'rm -f "${cfg:-/nonexistent}/config.json"; rmdir "${cfg:-/nonexistent}" 2>/dev/null || true' EXIT
  case $cmd in
    hash)
      printf '%s\n' "$hash"
      exit 0
      ;;
    resolve)
      # Read-only. Prints ghcr.io/<path>@<digest> of main's tag for this
      # content hash and exits 0, or exits 1 on a miss (or no token, or an
      # unreachable registry). It needs no Docker daemon.
      if digest=$(ghcr_digest "$path" "$tag"); then
        printf 'ghcr.io/%s@%s\n' "$path" "$digest"
        exit 0
      fi
      echo "ci-image-cache: $ref is not in ghcr.io (or the lookup failed)" >&2
      exit 1
      ;;
    pull)
      # The trust class (CI_CACHE_CLASS, else from the event): `main` for a
      # push or schedule, `mq` for merge_group, `pr` for the rest. On a
      # shared daemon a pull request job can leave any image under any tag,
      # so only an untrusted `pr` job uses a tag the daemon already holds.
      # Any other job takes main's image, and when it cannot, the held tag is
      # removed before the job builds. A trusted run also names the image it
      # takes by ID (<FAMILY>_VERIFIED_ID).
      class=${CI_CACHE_CLASS:-}
      if [ -z "$class" ]; then
        case ${GITHUB_EVENT_NAME:-} in
          push | schedule) class=main ;;
          merge_group) class=mq ;;
          *) class='pr' ;;
        esac
      fi
      case $class in pr | mq | main) ;; *) die "CI_CACHE_CLASS must be pr, mq or main: $class" ;; esac
      held=$(docker image inspect -f '{{.Id}}' "$local_tag" 2>/dev/null) || held=''
      distrust() {
        [ -n "$held" ] || return 0
        docker image rm "$local_tag" >/dev/null 2>&1 \
          || die "the daemon's $local_tag ($held) is not main's build and is in use; a $class job refuses it"
        echo "ci-image-cache: the daemon's $local_tag ($held) is not main's published build; a $class job does not use it"
        held=''
      }
      # On a trusted run the job's later steps start this family's containers
      # by the ID verified here, never by the tag.
      verified() {
        [ "$trusted" = 1 ] || return 0
        [ -n "${GITHUB_ENV:-}" ] || return 0
        if [ "$fam" = it ]; then echo "IT_VERIFIED_ID=$1" >> "$GITHUB_ENV"; else echo "TOOLCHAIN_VERIFIED_ID=$1" >> "$GITHUB_ENV"; fi
      }
      # The run's one build, handed over as an artifact (IMAGE_TAR, the
      # file `save` wrote). It must load as $local_tag with the builder's
      # image id (IMAGE_ID); anything else fails the job: a handover that
      # does not arrive is never answered by a second build.
      if [ -n "${IMAGE_TAR:-}" ]; then
        [ -s "$IMAGE_TAR" ] || die "the handed-over $fam image $IMAGE_TAR is missing or empty"
        docker load -q -i "$IMAGE_TAR" >/dev/null || die "docker load of $IMAGE_TAR failed"
        got=$(docker image inspect -f '{{.Id}}' "$local_tag" 2>/dev/null) || die "$IMAGE_TAR does not hold $local_tag"
        want=${IMAGE_ID:-}
        [ -n "$want" ] && [ "$got" = "$want" ] || die "$local_tag loaded as $got, not the builder's ${want:-<no id>}"
        verified "$got"
        echo "ci-image-cache: loaded $local_tag ($got), built once in this run"
        exit 0
      fi
      if [ -n "$held" ] && [ "$class" = pr ] && [ "$trusted" = 0 ]; then
        echo "ci-image-cache: the daemon holds $local_tag; no pull (a pr job)"
        exit 0
      fi
      if [ -z "${GHCR_TOKEN:-}" ]; then
        distrust
        echo "ci-image-cache: no GHCR_TOKEN (the job's GITHUB_TOKEN); the job builds $local_tag"
        exit 1
      fi
      # IMAGE_REF is the digest reference the run resolved once
      # (`resolve`); without it the job looks the tag up itself.
      if [ -n "${IMAGE_REF:-}" ]; then
        case $IMAGE_REF in
          "ghcr.io/$path@sha256:"*) digest=${IMAGE_REF#*@} ;;
          *) die "IMAGE_REF '$IMAGE_REF' is not a ghcr.io/$path digest reference" ;;
        esac
        [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || die "IMAGE_REF carries no sha256 digest"
      elif ! digest=$(ghcr_digest "$path" "$tag"); then
        distrust
        echo "ci-image-cache: $ref is not in ghcr.io (or the lookup failed); the job builds $local_tag"
        exit 1
      fi
      printf '%s' "$GHCR_TOKEN" | DOCKER_CONFIG=$cfg docker login ghcr.io -u x-access-token --password-stdin >/dev/null 2>&1 \
        || { distrust; echo "ci-image-cache: the ghcr.io login failed; the job builds $local_tag"; exit 1; }
      if ! DOCKER_CONFIG=$cfg docker pull -q "ghcr.io/$path@$digest" >/dev/null 2>&1; then
        distrust
        echo "ci-image-cache: the pull of ghcr.io/$path@$digest failed; the job builds $local_tag"
        exit 1
      fi
      got=$(docker image inspect -f '{{.Id}}' "ghcr.io/$path@$digest" 2>/dev/null) || got=''
      if [ -n "$held" ] && [ "$held" != "$got" ]; then
        echo "ci-image-cache: the daemon's $local_tag ($held) is not main's build ($got); main's replaces it"
      fi
      if [ "$trusted" = 1 ]; then
        # The ID is the by-digest reference's, which no other job can retag.
        # The job's build step still runs on a trusted run, and the Makefile's
        # docker-build-toolchain records this ID for the job's containers
        # without a build.
        [[ "$got" =~ ^sha256:[0-9a-f]{64}$ ]] \
          || { echo "ci-image-cache: ghcr.io/$path@$digest is not in the daemon after its pull; the job builds $local_tag"; exit 1; }
        docker tag "ghcr.io/$path@$digest" "$local_tag" || true
        verified "$got"
        echo "ci-image-cache: pulled ghcr.io/$path@$digest ($tag) as $got"
        exit 0
      fi
      docker tag "ghcr.io/$path@$digest" "$local_tag"
      docker image rm "ghcr.io/$path@$digest" >/dev/null 2>&1 || true   # untags only
      echo "ci-image-cache: pulled ghcr.io/$path@$digest ($tag) as $local_tag"
      exit 0
      ;;
    save)
      # `save <family> <file>` writes the image the daemon holds as
      # $local_tag to <file> for the run's other jobs and prints its id.
      [ -n "${1:-}" ] || die "usage: ci-image-cache.sh save toolchain|it <file>"
      got=$(docker image inspect -f '{{.Id}}' "$local_tag" 2>/dev/null) || die "the daemon holds no $local_tag to save"
      # A hand-off is a workflow artifact, which anyone who can read a
      # public repository's runs can download: the image is checked first.
      scripts/ci-image-history.sh "$local_tag" \
        || die "$local_tag carries a private address, a runner-provided address or a credential in its history or config; refusing to save it"
      docker save -o "$1" "$local_tag" || die "docker save of $local_tag failed"
      printf '%s\n' "$got"
      exit 0
      ;;
    publish)
      [ "${GITHUB_EVENT_NAME:-}" = push ] || [ "${GITHUB_EVENT_NAME:-}" = workflow_dispatch ] \
        || die "publish runs on a push to main or a dispatch on main only"
      [ "${GITHUB_REF:-}" = refs/heads/main ] || die "publish runs on main only"
      [ -n "${GHCR_TOKEN:-}" ] || die "GHCR_TOKEN is not set (the publishing job passes the workflow GITHUB_TOKEN)"
      printf '%s' "$GHCR_TOKEN" | DOCKER_CONFIG=$cfg docker login ghcr.io -u x-access-token --password-stdin >/dev/null
      if DOCKER_CONFIG=$cfg docker manifest inspect "$ref" >/dev/null 2>&1; then
        echo "ci-image-cache: ghcr.io holds $ref; nothing to publish"
        exit 0
      fi
      local id
      if [ "$fam" = toolchain ]; then
        make docker-build-toolchain "$@"
        # publish runs on a push or a dispatch, a trusted run, so
        # in-toolchain-image.sh starts its container by image ID only, and the daemon's tag is one a pull request's job can move. The
        # image is the ID docker-build-toolchain recorded, read with `make -s
        # toolchain-ref`, never the tag. The archive trivy scans, the history
        # check and the pushed tag all name that ID.
        id=$(make -s toolchain-ref "$@") || die "make -s toolchain-ref failed; refusing the push"
      else
        # The integration image is published as the run built it (its
        # build upgrades Alpine packages, so a rebuild can differ); never
        # rebuilt here. It is named by the ID `pull it` verified against the
        # builder's (IT_VERIFIED_ID, or IMAGE_ID in the same step).
        id=${IT_VERIFIED_ID:-${IMAGE_ID:-}}
        [ -n "$id" ] && [ "$(docker image inspect -f '{{.Id}}' "$local_tag" 2>/dev/null)" = "$id" ] \
          || die "the daemon holds no $local_tag with the run's build ID ${id:-<none>} (load the run's build first)"
      fi
      [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || die "the $fam image ID '$id' is not an image ID (sha256:<64 hex>); refusing the push"
      # The scan runs in the toolchain image, by ID on this trusted run.
      local scanner=$id
      if [ "$fam" = it ]; then
        scanner=${TOOLCHAIN_VERIFIED_ID:-}
        [[ "$scanner" =~ ^sha256:[0-9a-f]{64}$ ]] || scanner=$(make -s toolchain-ref) || die "make -s toolchain-ref failed; refusing the push"
      fi
      local tar=$fam-image.tar
      docker save -o "$tar" "$id"
      if ! scripts/in-toolchain-image.sh "$scanner" \
          trivy image --input "$tar" --ignore-unfixed --skip-dirs /opt/go/mod --severity CRITICAL,HIGH --exit-code 1; then
        rm -f "$tar"
        die "trivy image found a fixed CRITICAL or HIGH vulnerability in $local_tag ($id); refusing the push"
      fi
      rm -f "$tar"
      scripts/ci-image-history.sh "$id" \
        || die "$local_tag ($id) carries a private address in its history or config; refusing the push"
      docker tag "$id" "$ref"
      # ghcr.io at times denies the push that creates a new package and
      # takes the same push a minute later: a bounded retry, then a failure
      # that says what to check.
      try=1
      until DOCKER_CONFIG=$cfg docker push -q "$ref" >/dev/null; do
        [ "$try" -lt "${CI_PUBLISH_TRIES:-4}" ] \
          || die "ghcr.io refused the push of $ref $try times; if the package ghcr.io/$path exists, an organization owner adds this repository with the Write role under the package's Manage Actions access"
        echo "ci-image-cache: ghcr.io refused the push of $ref (attempt $try); retrying in ${CI_PUBLISH_WAIT:-30}s"
        sleep "${CI_PUBLISH_WAIT:-30}"
        try=$((try + 1))
      done
      digest=$(docker image inspect --format '{{index .RepoDigests 0}}' "$ref" 2>/dev/null || echo unknown)
      docker image rm "$ref" >/dev/null 2>&1 || true
      echo "ci-image-cache: published $local_tag as $digest"
      echo "::notice title=$fam-image::$digest"
      exit 0
      ;;
    *)
      die "usage: ci-image-cache.sh resolve|pull|hash [toolchain|it] | save toolchain|it <file> | publish [toolchain|it] [make args]"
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
# asked of the registry and never of the shared daemon. Prints
# nothing and fails when it cannot be read.
registry_digest() {
  DOCKER_CONFIG=$cfg docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' 2>/dev/null \
    | jq -er '.digest | select(type == "string" and test("^sha256:[0-9a-f]{64}$"))' 2>/dev/null
}

case ${1:-} in
  pull)
    # A pull request may use a tag the daemon holds. A trusted run never does,
    # because the shared daemon lets a pull request's job tag any image.
    if [ "$trusted" = 0 ] && docker image inspect "$local_tag" >/dev/null 2>&1; then
      echo "ci-image-cache: the daemon holds $local_tag; no pull"
      exit 0
    fi
    if [ "$trusted" = 1 ]; then
      echo "ci-image-cache: a trusted run ($GITHUB_EVENT_NAME) never uses the daemon's $local_tag; pulling it by the registry's digest"
      # The digest from the registry, then the pull of that digest. The
      # ID is the by-digest reference's, which no other job can retag.
      digest=$(registry_digest "$remote") \
        || { echo "ci-image-cache: the registry gave no digest for $remote (not there, unreachable, or no docker buildx); the job builds it"; exit 1; }
      DOCKER_CONFIG=$cfg docker pull -q "$repo@$digest" >/dev/null 2>&1 \
        || { echo "ci-image-cache: the pull of $repo@$digest failed; the job builds it"; exit 1; }
      id=$(docker image inspect --format '{{.Id}}' "$repo@$digest" 2>/dev/null) && [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || { echo "ci-image-cache: $repo@$digest is not in the daemon after its pull; the job builds it"; exit 1; }
      # The tag is for people only. Nothing in a trusted job reads it, because
      # the Makefile's docker-build-toolchain records this ID for the job's
      # containers.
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
    # Local difference from the template: nothing reaches the registry before the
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
    # Local difference from the template: publish makes no `docker tag` and no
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
    # Local difference from the template: cleanup gives up the image BEFORE
    # the promotion starts. The registry may accept the promotion before
    # imagetools reports success, and a lost response or a cancel looks like a
    # failure. Once $remote may be visible, another job on the shared daemon
    # may pull it and record this same ID, so the image is no longer this
    # job's alone. Whether the promotion succeeds, fails or is cancelled, the
    # image is left to the age-aware reaper, which finds it by the build's
    # ci.reap.repository label (the local toolchain repository). The
    # publish-images job runs reap-stale-ci-stacks.sh in an `if: always()`
    # step after this one. A failure before this point (build, check, upload)
    # still removes the image.
    built_id=""
    DOCKER_CONFIG=$cfg docker buildx imagetools create --tag "$remote" "$repo@$mdigest" >/dev/null \
      || die "promoting $repo@$mdigest to $remote failed; nothing was published under $remote (the built image is left to the reaper)"
    echo "ci-image-cache: published $local_tag as $repo@$mdigest ($id, checked before the push, promoted by digest)"
    ;;
  *)
    die "usage: ci-image-cache.sh pull | publish [make args]"
    ;;
esac

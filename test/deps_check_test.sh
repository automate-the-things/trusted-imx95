#!/usr/bin/env bash
# test/deps_check_test.sh: scripts/deps-check.sh reads the latest release of every
# pin class (tools, Alpine, Python requirements, workflow actions) through a stub
# curl that serves canned JSON per URL and records its arguments. Offline.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK=$ROOT/scripts/deps-check.sh
STUB_DIR=$TMP_ROOT/stub
mkdir -p "$STUB_DIR/bin" "$STUB_DIR/answers"
TOKEN="t$RANDOM$RANDOM$$"

# The stub answers a URL from answers/<url with every non-alphanumeric byte as _>:
# 200 and the file, or 404 with curl -f's exit 22. It refuses --opt=value for
# --write-out as curl does, keeps one line of arguments per call and the stdin of
# --config -.
cat >"$STUB_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_DIR/args.log"
out='' url='' cfg=0 wo=0 code='' hdr='' f=0
while [ $# -gt 0 ]; do
	case $1 in
	--write-out=*)
		echo "curl: option $1: is unknown" >&2
		exit 2
		;;
	-o) out=$2; shift ;;
	-D) hdr=$2; shift ;;
	-H) shift ;;
	-[!-]*f*) f=1 ;;
	--config) cfg=1; shift ;;
	--write-out) wo=1; shift ;;
	http*) url=$1 ;;
	esac
	shift
done
[ "$cfg" -eq 0 ] || cat >>"$STUB_DIR/stdin.log"
file=$STUB_DIR/answers/$(printf '%s' "$url" | tr -c 'A-Za-z0-9.' '_')
# <file>.code-token answers a request that sends the token (--config -), <file>.code any request, with that
# HTTP error and curl -f's exit 22; 000 is no HTTP reply at all (curl exit 28, a timeout).
# <file>.seq answers one call per line, first line first, before them (200 serves the file); <file>.retry-after
# is the Retry-After header of every error answer, <file>.ratelimit adds x-ratelimit-remaining: 0 to it. With no -f an HTTP error exits 0, as curl does.
if [ "$cfg" -eq 1 ] && [ -f "$file.code-token" ]; then code=$(<"$file.code-token"); elif [ -f "$file.code" ]; then code=$(<"$file.code"); fi
if [ -s "$file.seq" ]; then
	{ IFS= read -r code; cat >"$file.seq.next"; } <"$file.seq"
	mv "$file.seq.next" "$file.seq"
	[ "$code" != 200 ] || code=''
fi
if [ -n "$code" ]; then
	[ "$wo" -eq 0 ] || printf '%s' "$code"
	if [ "$code" = 000 ]; then exit 28; fi
	if [ -n "$hdr" ]; then
		printf 'HTTP/2 %s\r\n' "$code" >"$hdr"
		[ ! -f "$file.retry-after" ] || printf 'retry-after: %s\r\n' "$(<"$file.retry-after")" >>"$hdr"
		[ ! -f "$file.ratelimit" ] || printf 'x-ratelimit-remaining: 0\r\n' >>"$hdr"
	fi
	if [ "$f" -eq 1 ]; then exit 22; fi
	exit 0
fi
[ -z "$hdr" ] || printf 'HTTP/2 200\r\n' >"$hdr"
# answers/any_github_release, when present, answers every releases/latest URL that has no answer of its own.
if [ ! -f "$file" ] && [[ $url == https://api.github.com/repos/*/releases/latest ]]; then
	file=$STUB_DIR/answers/any_github_release
fi
if [ -f "$file" ]; then
	if [ -n "$out" ]; then cp "$file" "$out"; else cat "$file"; fi
	[ "$wo" -eq 0 ] || printf 200
	exit 0
fi
[ "$wo" -eq 0 ] || printf 404
exit 22
EOF
chmod +x "$STUB_DIR/bin/curl"
# The stub sleep records each wait, one per line, and returns at once: the retries' backoff costs no time here.
# shellcheck disable=SC2016 # the stub's own expansions
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"$STUB_DIR/sleep.log"\n' >"$STUB_DIR/bin/sleep"
chmod +x "$STUB_DIR/bin/sleep"

# answer <url> <body>
answer() {
	printf '%s' "$2" >"$STUB_DIR/answers/$(printf '%s' "$1" | tr -c 'A-Za-z0-9.' '_')"
}
gh() { answer "https://api.github.com/repos/$1/releases/latest" "{\"tag_name\":\"$2\",\"published_at\":\"$3\"}"; }
pypi() { answer "https://pypi.org/pypi/$1/json" "{\"info\":{\"version\":\"$2\"},\"urls\":[{\"upload_time_iso_8601\":\"$3.123456Z\"}]}"; }
# GITHUB_EVENT_NAME is cleared, so a CI run on a pull request judges "could not check" as every other event does;
# a case that needs an event sets it after dc.
dc() { env PATH="$STUB_DIR/bin:$PATH" STUB_DIR="$STUB_DIR" GITHUB_TOKEN="$TOKEN" GITHUB_EVENT_NAME= "$@"; }

old=$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%S)
sha=0123456789abcdef0123456789abcdef01234567

answer "https://registry.hub.docker.com/v2/repositories/library/alpine/tags?page_size=100" \
	"{\"results\":[{\"name\":\"3.24.4\",\"tag_last_pushed\":\"${old}Z\"},{\"name\":\"edge\",\"last_updated\":\"${old}Z\"}]}"
gh example/aaa v1.0.0 "${old}Z"
gh example/bbb v2.1.0 "${old}Z"
pypi fresh-pkg 1.0.0 "$old"
pypi stale-pkg 1.2.0 "$old"
gh example/uptodate v1.0.0 "${old}Z"
gh example/stale v1.2.0 "${old}Z"
gh example/coarse v6.2.0 "${old}Z"

pins=$TMP_ROOT/pins.sh
cat >"$pins" <<'EOF'
ALPINE_VERSION=3.24.4
AAA_REPO=example/aaa
AAA_VERSION=1.0.0
BBB_REPO=example/bbb
BBB_VERSION=2.0.0
CCC_REPO=example/ccc
CCC_VERSION=3.0.0
PINNED_TOOLS=AAA,BBB,CCC
EOF
reqs=$TMP_ROOT/requirements.txt
cat >"$reqs" <<'EOF'
# a comment
fresh-pkg==1.0.0 \
    --hash=sha256:aa
stale-pkg==1.0.0 \
    --hash=sha256:bb
gone-pkg==1.0.0 \
    --hash=sha256:cc
EOF
wf=$TMP_ROOT/wf
mkdir -p "$wf"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/uptodate@%s # v1.0.0\n      - uses: example/stale@%s # v1.0.0\n      - uses: example/coarse@%s # v6\n      - uses: ./local\n      - uses: example/loose@v1\n' \
	"$sha" "$sha" "$sha" >"$wf/x.yml"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/stale@%s # v1.0.0\n      - uses: example/missing@%s # v1.0.0\n' \
	"$sha" "$sha" >"$wf/y.yml"

# Every class, one outdated or unreadable item in each; none hides another.
run dc env DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "mixed run fails" 1 \
	"OK     AAA 1.0.0 (latest)" \
	"FAIL   BBB 2.0.0 is behind 2.1.0" \
	"FAIL   CCC: the latest release of example/ccc cannot be read (HTTP 404)" \
	"OK     ALPINE 3.24.4 (latest)" \
	"OK     PYPI:fresh-pkg 1.0.0 (latest)" \
	"FAIL   PYPI:stale-pkg 1.0.0 is behind 1.2.0" \
	"FAIL   PYPI:gone-pkg: the latest release cannot be read (HTTP 404)" \
	"OK     ACTION:example/uptodate 1.0.0 (latest)" \
	"FAIL   ACTION:example/stale 1.0.0 is behind 1.2.0" \
	"FAIL   ACTION:example/coarse: the comment 'v6' on the SHA pin must name the exact release" \
	"FAIL   ACTION:example/coarse 6 is behind 6.2.0" \
	"FAIL   ACTION:example/missing: the latest release of example/missing cannot be read (HTTP 404)"
if [[ "$OUT" == *"./local"* || "$OUT" == *"example/loose"* ]]; then fail "local and unpinned actions are not listed"; else pass "local and unpinned actions are not listed"; fi
stale_lines=0 stale_calls=0
while IFS= read -r l; do [[ $l != *"ACTION:example/stale"* ]] || stale_lines=$((stale_lines + 1)); done <<<"$OUT"
while IFS= read -r l; do [[ $l != *"repos/example/stale/"* ]] || stale_calls=$((stale_calls + 1)); done <"$STUB_DIR/args.log"
if [ "$stale_lines" = 1 ] && [ "$stale_calls" = 1 ]; then pass "an action used twice is looked up and reported once"; else fail "an action used twice is looked up and reported once" "lines $stale_lines, lookups $stale_calls"; fi

# curl takes no --opt=value; the token is on stdin only.
args=$(<"$STUB_DIR/args.log")
stdin=$(<"$STUB_DIR/stdin.log")
if [[ "$args" == *"--write-out="* ]]; then fail "no argument starts with --write-out="; else pass "no argument starts with --write-out="; fi
if [[ "$args" == *"$TOKEN"* ]]; then fail "no token on a curl command line"; else pass "no token on a curl command line"; fi
if [[ "$stdin" == *"header = \"Authorization: Bearer $TOKEN\""* ]]; then pass "the token reaches curl on stdin"; else fail "the token reaches curl on stdin"; fi
if [[ "$OUT" == *"$TOKEN"* ]]; then fail "no token in the output"; else pass "no token in the output"; fi

# Everything current: exit 0.
cat >"$pins" <<'EOF'
ALPINE_VERSION=3.24.4
AAA_REPO=example/aaa
AAA_VERSION=1.0.0
PINNED_TOOLS=AAA
EOF
printf 'fresh-pkg==1.0.0 \\\n    --hash=sha256:aa\n' >"$reqs"
rm "$wf/y.yml"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/uptodate@%s # v1.0.0\n' "$sha" >"$wf/x.yml"
run dc env DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "everything at its latest release passes" 0 "OK     PYPI:fresh-pkg" "OK     ACTION:example/uptodate"

# A SHA pin never moves: a major-only comment is not current while the latest is v6.2.0; the exact version is.
printf 'jobs:\n  j:\n    steps:\n      - uses: example/coarse@%s # v6\n' "$sha" >"$wf/x.yml"
run dc env DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a SHA pin commented with a major only is not OK" 1 "FAIL   ACTION:example/coarse: the comment 'v6' on the SHA pin must name the exact release"
if [[ "$OUT" == *"OK     ACTION:example/coarse"* ]]; then fail "a major-only SHA pin is not judged current"; else pass "a major-only SHA pin is not judged current"; fi
printf 'jobs:\n  j:\n    steps:\n      - uses: example/coarse@%s # v6.2.0\n' "$sha" >"$wf/x.yml"
run dc env DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a SHA pin commented with the exact latest version is OK" 0 "OK     ACTION:example/coarse 6.2.0 (latest)"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/uptodate@%s # v1.0.0\n' "$sha" >"$wf/x.yml"

# An outdated pin under 7 days old is reported, not failed.
new=$(date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%S)
pypi stale-pkg 1.2.0 "$new"
printf 'stale-pkg==1.0.0 \\\n    --hash=sha256:bb\n' >"$reqs"
run dc env DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a Python release under 7 days old is reported" 0 "REPORT PYPI:stale-pkg 1.0.0, latest 1.2.0"

# Without the file variables, and with DEPS_RELEASES_DIR, the new sections stay out.
: >"$STUB_DIR/args.log"
run dc "$CHECK" "$pins"
check "no Python or Actions section without the variables" 0 "OK     AAA"
args=$(<"$STUB_DIR/args.log")
if [[ "$args" == *pypi.org* ]]; then fail "PyPI is not read without DEPS_REQUIREMENTS"; else pass "PyPI is not read without DEPS_REQUIREMENTS"; fi
mkdir -p "$TMP_ROOT/rel"
printf 'v1.0.0 %sZ\n' "$old" >"$TMP_ROOT/rel/AAA"
# --fetch writes the tools' and the pinned actions' latest releases; a check with DEPS_RELEASES_DIR judges the
# actions from those files with no GitHub call, reads PyPI live, and fails an action with no file.
printf 'jobs:\n  j:\n    steps:\n      - uses: example/uptodate@%s # v1.0.0\n      - uses: example/stale@%s # v1.0.0\n' "$sha" "$sha" >"$wf/x.yml"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" --fetch "$TMP_ROOT/rel" "$pins"
check "--fetch writes the pinned actions' releases" 0 "FETCH  AAA v1.0.0" "FETCH  ACTION:example/uptodate v1.0.0" "FETCH  ACTION:example/stale v1.2.0"
if [ -s "$TMP_ROOT/rel/ACTION@example@stale" ]; then pass "--fetch writes one file per action"; else fail "--fetch writes one file per action"; fi
: >"$STUB_DIR/args.log"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel" DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "DEPS_RELEASES_DIR still judges the Python and Actions pins" 1 \
	"OK     AAA 1.0.0 (latest)" \
	"REPORT PYPI:stale-pkg 1.0.0, latest 1.2.0" \
	"OK     ACTION:example/uptodate 1.0.0 (latest)" \
	"FAIL   ACTION:example/stale 1.0.0 is behind 1.2.0"
args=$(<"$STUB_DIR/args.log")
if [[ "$args" == *api.github.com* ]]; then fail "DEPS_RELEASES_DIR makes no GitHub call"; else pass "DEPS_RELEASES_DIR makes no GitHub call"; fi
if [[ "$OUT" == *SKIP* ]]; then fail "DEPS_RELEASES_DIR skips nothing"; else pass "DEPS_RELEASES_DIR skips nothing"; fi
printf 'jobs:\n  j:\n    steps:\n      - uses: example/unfetched@%s # v1.0.0\n' "$sha" >"$wf/z.yml"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "an action --fetch did not write fails with DEPS_RELEASES_DIR" 1 \
	"FAIL   ACTION:example/unfetched: the latest release of example/unfetched cannot be read ($TMP_ROOT/rel/ACTION@example@unfetched holds no release tag and date)"
rm "$wf/z.yml"

# .yaml workflows are read beside .yml ones, by the check and by --fetch.
printf 'jobs:\n  j:\n    steps:\n      - uses: example/uptodate@%s # v1.0.0\n' "$sha" >"$wf/x.yml"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/coarse@%s # v6\n' "$sha" >"$wf/w.yaml"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a pin in a .yaml workflow is checked beside the .yml ones" 1 \
	"OK     ACTION:example/uptodate 1.0.0 (latest)" \
	"FAIL   ACTION:example/coarse: the comment 'v6' on the SHA pin must name the exact release"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" --fetch "$TMP_ROOT/rel" "$pins"
check "--fetch reads .yaml workflows" 0 "FETCH  ACTION:example/coarse v6.2.0"
rm "$wf/w.yaml"
mkdir -p "$TMP_ROOT/wf-yaml"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/stale@%s # v1.0.0\n' "$sha" >"$TMP_ROOT/wf-yaml/only.yaml"
run dc env DEPS_WORKFLOWS="$TMP_ROOT/wf-yaml" "$CHECK" "$pins"
check "a directory of .yaml workflows alone is checked" 1 "FAIL   ACTION:example/stale 1.0.0 is behind 1.2.0"

# With DEPS_RELEASES_DIR, which CI sets, a stale Python pin and a stale action fail as they do without it.
pypi stale-pkg 1.2.0 "$old"
printf 'stale-pkg==1.0.0 \\\n    --hash=sha256:bb\n' >"$reqs"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/stale@%s # v1.0.0\n' "$sha" >"$wf/x.yml"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel" DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "with DEPS_RELEASES_DIR a stale Python pin and a stale action fail" 1 \
	"FAIL   PYPI:stale-pkg 1.0.0 is behind 1.2.0" \
	"FAIL   ACTION:example/stale 1.0.0 is behind 1.2.0"

# A stale pin in a .yaml workflow fails in a directory that also holds .yml workflows.
printf 'jobs:\n  j:\n    steps:\n      - uses: example/uptodate@%s # v1.0.0\n' "$sha" >"$wf/x.yml"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/stale@%s # v1.0.0\n' "$sha" >"$wf/w.yaml"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a stale .yaml pin fails beside .yml workflows with DEPS_RELEASES_DIR" 1 \
	"OK     ACTION:example/uptodate 1.0.0 (latest)" \
	"FAIL   ACTION:example/stale 1.0.0 is behind 1.2.0"
rm "$wf/w.yaml"

# A Python pin that a package pinned beside it caps below the latest release is CAPPED; a stale pin that nothing
# caps, one whose requirement still admits the latest release, and one capped only behind an extra still fail.
pypi_meta() { answer "https://pypi.org/pypi/$1/$2/json" "{\"info\":{\"requires_dist\":$3}}"; }
pypi parent-pkg 2.0.0 "$old"
for p in capped-pkg tilde-pkg loose-pkg extra-pkg; do pypi "$p" 1.2.0 "$old"; done
pypi_meta parent-pkg 2.0.0 '["capped-pkg (>=1.0,<1.1)", "tilde-pkg~=1.0.0; python_version >= \"3.9\"", "loose-pkg>=1.0", "extra-pkg<1.1; extra == \"x\""]'
for p in parent-pkg capped-pkg tilde-pkg; do printf '%s==%s \\\n    --hash=sha256:dd\n' "$p" "$([ "$p" = parent-pkg ] && echo 2.0.0 || echo 1.0.0)"; done >"$reqs"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel" DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "pins an upstream requirement caps below the latest release are CAPPED, not failed" 0 \
	"OK     PYPI:parent-pkg 2.0.0 (latest)" \
	"CAPPED PYPI:capped-pkg 1.0.0, latest 1.2.0 is excluded by the requirement of parent-pkg" \
	"CAPPED PYPI:tilde-pkg 1.0.0, latest 1.2.0 is excluded by the requirement of parent-pkg"
printf '%s==1.0.0 \\\n    --hash=sha256:dd\n' loose-pkg extra-pkg stale-pkg >>"$reqs"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel" DEPS_REQUIREMENTS="$reqs" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a stale pin no requirement caps still fails beside capped ones" 1 \
	"CAPPED PYPI:capped-pkg 1.0.0" \
	"FAIL   PYPI:loose-pkg 1.0.0 is behind 1.2.0" \
	"FAIL   PYPI:extra-pkg 1.0.0 is behind 1.2.0" \
	"FAIL   PYPI:stale-pkg 1.0.0 is behind 1.2.0"

# A 401 with the token, or a 403 with no rate-limit header, is asked once more without it, and the anonymous answer
# is judged (#372, #178); a 403 with x-ratelimit-remaining 0 or a Retry-After keeps the token. A 403, 429, 5xx or no reply is retried: 3 tries, waits from 5 s doubling (the Retry-After when longer), and
# under 60 s of waiting in the whole run. A lookup still unanswered is "could not check": it fails (fail closed) in a
# live check, in --fetch and in the DEPS_RELEASES_DIR check on every event but pull_request,
# pull_request_target and merge_group, where it warns. A readable stale release still fails, and so does a 404.
# refuse <owner/repo> <status> [token]: the stub answers the repo's latest release with an HTTP error, only to a
# request with the token when "token" is given.
refuse() { printf '%s' "$2" >"$STUB_DIR/answers/$(printf 'https://api.github.com/repos/%s/releases/latest' "$1" | tr -c 'A-Za-z0-9.' '_').code${3:+-$3}"; }
# answer_seq <owner/repo> <status>...: the stub answers the repo's latest release with these statuses, one per call.
answer_seq() { printf '%s\n' "${@:2}" >"$STUB_DIR/answers/$(printf 'https://api.github.com/repos/%s/releases/latest' "$1" | tr -c 'A-Za-z0-9.' '_').seq"; }
# retry_after <owner/repo> <seconds>: every error answer for the repo carries that Retry-After.
retry_after() { printf '%s' "$2" >"$STUB_DIR/answers/$(printf 'https://api.github.com/repos/%s/releases/latest' "$1" | tr -c 'A-Za-z0-9.' '_').retry-after"; }
# ratelimit <owner/repo>: every error answer for the repo carries x-ratelimit-remaining: 0.
ratelimit() { : >"$STUB_DIR/answers/$(printf 'https://api.github.com/repos/%s/releases/latest' "$1" | tr -c 'A-Za-z0-9.' '_').ratelimit"; }
# calls <owner/repo>: the stub's calls for the repo's latest release, one argument line each.
calls() { local l; while IFS= read -r l; do [[ $l != *"repos/$1/releases/latest"* ]] || printf '%s\n' "$l"; done <"$STUB_DIR/args.log"; }
# with_token <owner/repo> <n>: the repo was asked <n> times, every time with the token (--config -).
with_token() {
	local l n=0
	while IFS= read -r l; do
		[[ $l == *"--config"* ]] || return 1
		n=$((n + 1))
	done < <(calls "$1")
	[ "$n" = "$2" ]
}
# waits: the stub sleep's waits of the last run, on one line.
waits() { local l s=''; while IFS= read -r l; do s+="$l "; done <"$STUB_DIR/sleep.log"; printf '%s' "$s"; }
fresh_logs() { : >"$STUB_DIR/args.log"; : >"$STUB_DIR/sleep.log"; }
tool_pins() { printf 'ALPINE_VERSION=3.24.4\n'; for t in "$@"; do printf '%s_REPO=example/%s\n%s_VERSION=1.0.0\n' "${t%%:*}" "${t#*:}" "${t%%:*}"; done; }
gh example/orgpolicy v1.0.0 "${old}Z"
refuse example/orgpolicy 401 token
refuse example/refused 403
refuse example/limited 429
refuse example/down 503
refuse example/timeout 000
tool_pins POL:orgpolicy >"$pins"
printf 'PINNED_TOOLS=POL\n' >>"$pins"
fresh_logs
run dc "$CHECK" "$pins"
check "a 401 with the token, then an answer without it, passes on the anonymous answer" 0 "OK     POL 1.0.0 (latest)"
pol=$(calls example/orgpolicy)
if [ "$(printf '%s\n' "$pol" | wc -l)" = 2 ] && [[ $(printf '%s\n' "$pol" | head -n 1) == *"--config"* ]] &&
	[[ $(printf '%s\n' "$pol" | tail -n 1) != *"--config"* ]] && [ -z "$(waits)" ]; then
	pass "the 401 is asked once more, without the token and with no wait"
else
	fail "the 401 is asked once more, without the token and with no wait" "$pol / waits: $(waits)"
fi

# A 403 with no rate-limit header (a policy refusing the token), then an anonymous answer: passes, and the second
# request carries no token and comes with no wait (#178).
gh example/policy403 v1.0.0 "${old}Z"
refuse example/policy403 403 token
tool_pins P43:policy403 >"$pins"
printf 'PINNED_TOOLS=P43\n' >>"$pins"
fresh_logs
run dc "$CHECK" "$pins"
check "a 403 with no rate-limit header, then an answer without the token, passes" 0 "OK     P43 1.0.0 (latest)"
pol=$(calls example/policy403)
if [ "$(printf '%s\n' "$pol" | wc -l)" = 2 ] && [[ $(printf '%s\n' "$pol" | head -n 1) == *"--config"* ]] &&
	[[ $(printf '%s\n' "$pol" | tail -n 1) != *"--config"* ]] && [ -z "$(waits)" ]; then
	pass "a 403 with no rate-limit header is asked once more, without the token and with no wait"
else
	fail "a 403 with no rate-limit header is asked once more, without the token and with no wait" "$pol / waits: $(waits)"
fi

# A 403 with x-ratelimit-remaining 0, then the answer: the retry keeps the token and passes.
gh example/flaky v1.0.0 "${old}Z"
answer_seq example/flaky 403 200
ratelimit example/flaky
tool_pins FLK:flaky >"$pins"
printf 'PINNED_TOOLS=FLK\n' >>"$pins"
fresh_logs
run dc "$CHECK" "$pins"
check "a 403 with the token, then an answer, passes" 0 "OK     FLK 1.0.0 (latest)" "RETRY  example/flaky: HTTP 403, try 2 of 3 in 5s"
if with_token example/flaky 2 && [ "$(waits)" = "5 " ]; then
	pass "a 403 is asked again with the token, after one wait"
else
	fail "a 403 is asked again with the token, after one wait" "$(calls example/flaky | wc -l) calls, waits: $(waits)"
fi
if [[ "$OUT" == *"$TOKEN"* ]]; then fail "no token in the output of a 403 retry"; else pass "no token in the output of a 403 retry"; fi

# A 403 with a Retry-After, then the answer: the rate limit too, the retry keeps the token.
gh example/later v1.0.0 "${old}Z"
answer_seq example/later 403 200
retry_after example/later 3
tool_pins LAT:later >"$pins"
printf 'PINNED_TOOLS=LAT\n' >>"$pins"
fresh_logs
run dc "$CHECK" "$pins"
check "a 403 with a Retry-After, then an answer, passes" 0 "OK     LAT 1.0.0 (latest)" "RETRY  example/later: HTTP 403, try 2 of 3 in 5s"
if with_token example/later 2 && [ "$(waits)" = "5 " ]; then
	pass "a 403 with a Retry-After is asked again with the token"
else
	fail "a 403 with a Retry-After is asked again with the token" "$(calls example/later | wc -l) calls, waits: $(waits)"
fi

# Two 429s with a Retry-After of 7 s, then the answer: the waits grow and honour the header when it is longer.
gh example/patient v1.0.0 "${old}Z"
answer_seq example/patient 429 429 200
retry_after example/patient 7
tool_pins PAT:patient >"$pins"
printf 'PINNED_TOOLS=PAT\n' >>"$pins"
fresh_logs
run dc "$CHECK" "$pins"
check "two 429s with a Retry-After, then an answer, pass" 0 "OK     PAT 1.0.0 (latest)"
if with_token example/patient 3 && [ "$(waits)" = "7 10 " ]; then
	pass "the waits grow and honour Retry-After"
else
	fail "the waits grow and honour Retry-After" "waits: $(waits)"
fi
# A Retry-After past the run's wait budget is not waited for: the lookup is unchecked at once.
answer_seq example/patient 429 200
retry_after example/patient 120
fresh_logs
run dc "$CHECK" "$pins"
check "a Retry-After past the wait budget is not waited for" 1 "FAIL   could not check PAT (HTTP 429)"
if [ -z "$(waits)" ]; then pass "no wait past the budget"; else fail "no wait past the budget" "waits: $(waits)"; fi
rm -f "$STUB_DIR/answers/"*patient*.retry-after

# A 429 on every try: "could not check" warns on a pull request's run and a merge queue run, and fails on every other event.
tool_pins LIM:limited >"$pins"
printf 'PINNED_TOOLS=LIM\n' >>"$pins"
fresh_logs
run dc env GITHUB_EVENT_NAME=pull_request "$CHECK" "$pins"
check "a 429 on every try warns on pull_request" 0 \
	"WARN   could not check LIM (HTTP 429): the latest release of example/limited cannot be read (a pull_request run warns"
if with_token example/limited 3 && [ "$(waits)" = "5 10 " ]; then
	pass "a 429 is tried 3 times with the token, the waits growing"
else
	fail "a 429 is tried 3 times with the token, the waits growing" "$(calls example/limited | wc -l) calls, waits: $(waits)"
fi
run dc env GITHUB_EVENT_NAME=pull_request_target "$CHECK" "$pins"
check "a 429 on every try warns on pull_request_target" 0 "WARN   could not check LIM (HTTP 429)"
run dc env GITHUB_EVENT_NAME=merge_group "$CHECK" "$pins"
check "a 429 on every try warns on merge_group" 0 \
	"WARN   could not check LIM (HTTP 429): the latest release of example/limited cannot be read (a merge_group run warns"
run dc env GITHUB_EVENT_NAME=schedule "$CHECK" "$pins"
check "a 429 on every try fails on schedule" 1 "FAIL   could not check LIM (HTTP 429)"
run dc env GITHUB_EVENT_NAME=push "$CHECK" "$pins"
check "a 429 on every try fails on push" 1 "FAIL   could not check LIM (HTTP 429)"
run dc env -u GITHUB_EVENT_NAME "$CHECK" "$pins"
check "a 429 on every try fails with GITHUB_EVENT_NAME unset" 1 "FAIL   could not check LIM (HTTP 429)"

# A 403 on every try, asked again without the token (no rate-limit header) and refused again: the merge queue's
# run warns and passes, as a pull request's does; schedule and push still fail.
tool_pins REF:refused >"$pins"
printf 'PINNED_TOOLS=REF\n' >>"$pins"
fresh_logs
run dc env GITHUB_EVENT_NAME=merge_group "$CHECK" "$pins"
check "a 403 on every try warns and passes on merge_group" 0 \
	"WARN   could not check REF (HTTP 403): the latest release of example/refused cannot be read (a merge_group run warns"
run dc env GITHUB_EVENT_NAME=schedule "$CHECK" "$pins"
check "a 403 on every try fails on schedule" 1 "FAIL   could not check REF (HTTP 403)"
run dc env GITHUB_EVENT_NAME=push "$CHECK" "$pins"
check "a 403 on every try fails on push" 1 "FAIL   could not check REF (HTTP 403)"

tool_pins REF:refused LIM:limited DOWN:down SLOW:timeout >"$pins"
printf 'PINNED_TOOLS=REF,LIM,DOWN,SLOW\n' >>"$pins"
fresh_logs
run dc "$CHECK" "$pins"
check "a 403, a 429, a 503 and no reply on every try fail as could not check" 1 \
	"FAIL   could not check REF (HTTP 403)" \
	"FAIL   could not check LIM (HTTP 429)" \
	"FAIL   could not check DOWN (HTTP 503)" \
	"FAIL   could not check SLOW (curl exit 28)"
ref=$(calls example/refused)
if [ "$(printf '%s\n' "$ref" | wc -l)" = 4 ] && [[ $(printf '%s\n' "$ref" | head -n 1) == *"--config"* ]] &&
	[[ $(printf '%s\n' "$ref" | tail -n 3) != *"--config"* ]]; then
	pass "a 403 with no rate-limit header goes on without the token, its retries unchanged"
else
	fail "a 403 with no rate-limit header goes on without the token, its retries unchanged" "$ref"
fi
total=0
while IFS= read -r l; do total=$((total + l)); done <"$STUB_DIR/sleep.log"
if [ "$total" -gt 0 ] && [ "$total" -lt 60 ]; then
	pass "the run waits under 60 s in all"
else
	fail "the run waits under 60 s in all" "waits: $(waits)"
fi
run dc env GITHUB_EVENT_NAME=push "$CHECK" "$pins"
check "a 403 refused with and without the token fails on push" 1 "FAIL   could not check REF (HTTP 403)"
run dc env GITHUB_EVENT_NAME=pull_request "$CHECK" "$pins"
check "a 403 refused with and without the token warns on pull_request" 0 "WARN   could not check REF (HTTP 403)"
run dc env GITHUB_TOKEN= "$CHECK" "$pins"
check "with no token a 403 fails too" 1 "FAIL   could not check REF (HTTP 403)"
tool_pins REF:refused LIM:limited BBB:bbb CCC:ccc >"$pins"
printf 'PINNED_TOOLS=REF,LIM,BBB,CCC\n' >>"$pins"
run dc "$CHECK" "$pins"
check "a readable stale release and a 404 still fail beside unchecked ones" 1 \
	"FAIL   could not check REF (HTTP 403)" \
	"FAIL   could not check LIM (HTTP 429)" \
	"FAIL   BBB 1.0.0 is behind 2.1.0" \
	"FAIL   CCC: the latest release of example/ccc cannot be read (HTTP 404)"
run dc env GITHUB_EVENT_NAME=pull_request "$CHECK" "$pins"
check "on pull_request a stale release and a 404 still fail beside warned ones" 1 \
	"WARN   could not check REF (HTTP 403)" \
	"FAIL   BBB 1.0.0 is behind 2.1.0" \
	"FAIL   CCC: the latest release of example/ccc cannot be read (HTTP 404)"
run dc env GITHUB_EVENT_NAME=merge_group "$CHECK" "$pins"
check "on merge_group a 403 warns and a stale release and a 404 still fail" 1 \
	"WARN   could not check REF (HTTP 403)" \
	"FAIL   BBB 1.0.0 is behind 2.1.0" \
	"FAIL   CCC: the latest release of example/ccc cannot be read (HTTP 404)"
# --fetch records the miss and fails, and the check that reads its files (CI's second step) fails on it; an action too.
tool_pins REF:refused AAA:aaa >"$pins"
printf 'PINNED_TOOLS=REF,AAA\n' >>"$pins"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/refused@%s # v1.0.0\n      - uses: example/uptodate@%s # v1.0.0\n' "$sha" "$sha" >"$wf/x.yml"
rm -rf "$TMP_ROOT/rel-372"
mkdir -p "$TMP_ROOT/rel-372"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" --fetch "$TMP_ROOT/rel-372" "$pins"
check "--fetch fails a lookup it could not read and still fetches the rest" 1 \
	"FAIL   could not check REF (HTTP 403)" \
	"FETCH  AAA v1.0.0" \
	"FAIL   could not check ACTION:example/refused (HTTP 403)" \
	"FETCH  ACTION:example/uptodate v1.0.0"
if [ "$(<"$TMP_ROOT/rel-372/REF")" = "UNCHECKED HTTP 403" ] && [ "$(<"$TMP_ROOT/rel-372/ACTION@example@refused")" = "UNCHECKED HTTP 403" ]; then
	pass "--fetch records an UNCHECKED release for a tool and an action"
else
	fail "--fetch records an UNCHECKED release for a tool and an action"
fi
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel-372" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "DEPS_RELEASES_DIR fails an UNCHECKED record" 1 \
	"FAIL   could not check REF (HTTP 403)" \
	"OK     AAA 1.0.0 (latest)" \
	"FAIL   could not check ACTION:example/refused (HTTP 403)" \
	"OK     ACTION:example/uptodate 1.0.0 (latest)"
# On a pull request both CI steps warn: --fetch on the runner, and the check in the toolchain image, which reads the
# event from the step's make command line.
run dc env GITHUB_EVENT_NAME=pull_request DEPS_WORKFLOWS="$wf" "$CHECK" --fetch "$TMP_ROOT/rel-372" "$pins"
check "--fetch on pull_request warns on a lookup it could not read" 0 \
	"WARN   could not check REF (HTTP 403)" \
	"WARN   could not check ACTION:example/refused (HTTP 403)"
run dc env GITHUB_EVENT_NAME=pull_request DEPS_RELEASES_DIR="$TMP_ROOT/rel-372" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "DEPS_RELEASES_DIR on pull_request warns on an UNCHECKED record" 0 \
	"WARN   could not check REF (HTTP 403)" \
	"WARN   could not check ACTION:example/refused (HTTP 403)"
run dc env GITHUB_EVENT_NAME=schedule DEPS_RELEASES_DIR="$TMP_ROOT/rel-372" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "DEPS_RELEASES_DIR on schedule fails an UNCHECKED record" 1 "FAIL   could not check REF (HTTP 403)"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "a live action lookup refused on every try fails" 1 "FAIL   could not check ACTION:example/refused (HTTP 403)"
if [[ "$OUT" == *"$TOKEN"* ]]; then fail "no token in the output after a retry"; else pass "no token in the output after a retry"; fi

# scans.yml's make deps-check step runs in the toolchain image, which inherits no runner variable: the step passes the
# event on make's command line (and no token), and make exports a command-line variable to the recipe's deps-check.sh.
step=''
# shellcheck disable=SC2016 # the workflow's text, matched literally
while IFS= read -r l; do
	[[ $l != *'in-toolchain-image.sh "$TOOLCHAIN_IMAGE" make deps-check'* ]] || step=$l
done <"$ROOT/.github/workflows/scans.yml"
# shellcheck disable=SC2016 # the workflow's text, matched literally
if [[ $step == *' GITHUB_EVENT_NAME="${GITHUB_EVENT_NAME:-}"'* ]] && [[ $step != *TOKEN* ]]; then
	pass "the make deps-check step passes GITHUB_EVENT_NAME into the toolchain image, and no token"
else
	fail "the make deps-check step passes GITHUB_EVENT_NAME into the toolchain image, and no token" "${step:-no such step}"
fi

# #460, docs/maintenance/dependency-updates.md: deps-check reads upstream releases and the GitHub API, so it never runs in ci.yml (a PR or
# merge-queue gate); scans.yml's deps-check job runs it, on main and on a schedule or dispatch event only.
# wf_steps <file>: print the file's step names and run lines that fetch releases or run make deps-check.
wf_steps() {
	local l
	while IFS= read -r l; do
		case $l in
		*"- name: Fetch the tools' latest releases"* | *"- name: make deps-check"* | *"deps-check.sh --fetch"* | *"make deps-check"*) printf '%s\n' "$l" ;;
		esac
	done <"$1"
}
# Comment lines (the history of the move) are not steps.
ci_hits=$(wf_steps "$ROOT/.github/workflows/ci.yml" | while IFS= read -r l; do
	t=${l#"${l%%[![:space:]]*}"}
	case $t in '#'*) ;; *) printf '%s\n' "$l" ;; esac
done)
if [ -z "$ci_hits" ]; then
	pass "ci.yml has no release fetch and no make deps-check step (#460)"
else
	fail "ci.yml has no release fetch and no make deps-check step (#460)" "$ci_hits"
fi
scans_hits=$(wf_steps "$ROOT/.github/workflows/scans.yml")
case $scans_hits in
*"- name: Fetch the tools' latest releases"*"deps-check.sh --fetch"*"- name: make deps-check"*"make deps-check"*)
	pass "scans.yml fetches the tools' latest releases, then runs make deps-check (#460)"
	;;
*) fail "scans.yml fetches the tools' latest releases, then runs make deps-check (#460)" "${scans_hits:-no such steps}" ;;
esac
# The scans.yml job's if: runs it on main, on a schedule or a dispatch, and never on a pull request, merge group or push.
job_if=''
in_job=0
while IFS= read -r l; do
	case $l in
	'  deps-check:') in_job=1 ;;
	'  '[a-z]*:) in_job=0 ;;
	'    if: '*) [ "$in_job" = 1 ] && job_if=$l ;;
	esac
done <"$ROOT/.github/workflows/scans.yml"
# shellcheck disable=SC2016 # the workflow's text, matched literally
want_if="    if: \${{ github.server_url == 'https://github.com' && github.ref == 'refs/heads/main' && (github.event_name == 'schedule' || github.event_name == 'workflow_dispatch') }}"
if [ "$job_if" = "$want_if" ]; then
	pass "scans.yml's deps-check job runs on main on a schedule or dispatch only (#460)"
else
	fail "scans.yml's deps-check job runs on main on a schedule or dispatch only (#460)" "${job_if:-no deps-check job}"
fi
# shellcheck disable=SC2016 # make's $$ reaches the recipe's shell
printf 'x:\n\t@printf "%%s\\n" "$$GITHUB_EVENT_NAME"\n' >"$TMP_ROOT/export.mk"
run env -u GITHUB_EVENT_NAME make -s -f "$TMP_ROOT/export.mk" x GITHUB_EVENT_NAME=pull_request
check "make exports a command-line GITHUB_EVENT_NAME to its recipe" 0 "pull_request"
# Under bash -x no traced line carries the token, from GITHUB_TOKEN or from GH_TOKEN, on a first answer or a retry.
# The failure message names the variable only: it never prints the trace, which would print the token.
tool_pins POL:orgpolicy AAA:aaa >"$pins"
printf 'PINNED_TOOLS=POL,AAA\n' >>"$pins"
trace_tok=$(printf '%s%s%s' trace "$RANDOM" "$$")
run dc env GITHUB_TOKEN="$trace_tok" GH_TOKEN= bash -x "$CHECK" "$pins"
if [[ "$OUT" == *"$trace_tok"* ]]; then fail "bash -x traces no GITHUB_TOKEN value"; elif [[ "$OUT" != *"+ "* ]]; then fail "bash -x traces the run"; else pass "bash -x traces no GITHUB_TOKEN value"; fi
run dc env GITHUB_TOKEN= GH_TOKEN="$trace_tok" bash -x "$CHECK" "$pins"
if [[ "$OUT" == *"$trace_tok"* ]]; then fail "bash -x traces no GH_TOKEN value"; elif [[ "$OUT" != *"+ "* ]]; then fail "bash -x traces the run"; else pass "bash -x traces no GH_TOKEN value"; fi

# #178: an action whose latest release is not a version tag (codeql-action's is codeql-bundle-v<n>) is judged against
# its newest published release with a version tag, from the releases list; drafts and prereleases do not count.
# rel <tag> <date> <draft> <prerelease>: one release of a releases list.
rel() { printf '{"tag_name":"%s","published_at":"%s","draft":%s,"prerelease":%s}' "$1" "$2" "$3" "$4"; }
mid=$(date -u -d '10 days ago' +%Y-%m-%dT%H:%M:%S)
gh example/bundle codeql-bundle-v2.27.6 "${new}Z"
answer "https://api.github.com/repos/example/bundle/releases?per_page=100" "[$(rel codeql-bundle-v2.27.6 "${new}Z" false false),$(rel v4.32.0 "${mid}Z" true false),$(rel v4.32.1 "${mid}Z" false true),$(rel v4.31.5 "${old}Z" false false),$(rel v4.31.4 "$(date -u -d '40 days ago' +%Y-%m-%dT%H:%M:%S)Z" false false)]"
gh example/nover bundle-x "${old}Z"
answer "https://api.github.com/repos/example/nover/releases?per_page=100" "[$(rel bundle-x "${old}Z" false false),$(rel v1.0.0 "${old}Z" true false),$(rel v1.1.0 "${old}Z" false true)]"
tool_pins AAA:aaa >"$pins"
printf 'PINNED_TOOLS=AAA\n' >>"$pins"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/bundle@%s # v4.31.5\n' "$sha" >"$wf/x.yml"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "(a) a non-version latest tag: a pin at the newest version release is OK" 0 "OK     ACTION:example/bundle 4.31.5 (latest)"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/bundle@%s # v4.31.4\n' "$sha" >"$wf/x.yml"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "(a) a non-version latest tag: a pin behind a version release over 7 days old fails" 1 "FAIL   ACTION:example/bundle 4.31.4 is behind 4.31.5"
printf 'jobs:\n  j:\n    steps:\n      - uses: example/nover@%s # v1.0.0\n' "$sha" >"$wf/x.yml"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "(b) no published version release in the list fails as cannot be read" 1 \
	"FAIL   ACTION:example/nover: the latest release of example/nover cannot be read"
if [[ "$OUT" == *"could not check"* ]]; then fail "(b) is not judged could not check"; else pass "(b) is not judged could not check"; fi
printf 'jobs:\n  j:\n    steps:\n      - uses: example/bundle@%s # v4.31.4\n' "$sha" >"$wf/x.yml"
rm -rf "$TMP_ROOT/rel-178"
mkdir -p "$TMP_ROOT/rel-178"
run dc env DEPS_WORKFLOWS="$wf" "$CHECK" --fetch "$TMP_ROOT/rel-178" "$pins"
check "(c) --fetch writes the newest version release of a non-version latest tag" 0 "FETCH  ACTION:example/bundle v4.31.5"
fresh_logs
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel-178" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "(c) DEPS_RELEASES_DIR read-back gives the same verdict" 1 "FAIL   ACTION:example/bundle 4.31.4 is behind 4.31.5"
args=$(<"$STUB_DIR/args.log")
if [[ "$args" == *api.github.com* ]]; then fail "(c) the read-back makes no GitHub call"; else pass "(c) the read-back makes no GitHub call"; fi
printf 'jobs:\n  j:\n    steps:\n      - uses: example/bundle@%s # v4.31.5\n' "$sha" >"$wf/x.yml"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel-178" DEPS_WORKFLOWS="$wf" "$CHECK" "$pins"
check "(c) DEPS_RELEASES_DIR read-back of a pin at the newest version release is OK" 0 "OK     ACTION:example/bundle 4.31.5 (latest)"

# The repository's own workflows: every SHA pin's comment names an exact release, and --fetch with its default
# directory reads them. Every action's latest release is served as the same canned answer.
answer any-github-release "{\"tag_name\":\"v1.0.0\",\"published_at\":\"${old}Z\"}"
rm -rf "$TMP_ROOT/rel-repo"
run dc "$CHECK" --fetch "$TMP_ROOT/rel-repo" "$pins"
check "--fetch reads the repository's workflows by default" 0 "FETCH  ACTION:actions/checkout"
run dc env DEPS_RELEASES_DIR="$TMP_ROOT/rel-repo" DEPS_WORKFLOWS="$ROOT/.github/workflows" "$CHECK" "$pins"
if [[ "$OUT" == *"ACTION:actions/checkout "*" is behind 1.0.0"* && "$OUT" != *"must name the exact release"* && "$OUT" != *"cannot be read"* ]]; then
	pass "every SHA pin in .github/workflows names an exact release"
else
	fail "every SHA pin in .github/workflows names an exact release" "$(printf '%s\n' "$OUT" | while IFS= read -r l; do [[ $l != *"must name the exact release"* ]] || printf '%s\n' "$l"; done)"
fi

finish

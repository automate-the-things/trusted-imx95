#!/usr/bin/env bash
# nxpele-ro.sh: run SPSDK's nxpele for a read-only EdgeLock Enclave command only.
#
#   nxpele-ro.sh [global options] <command> [command options]
#
# The allowed commands are the reads of nxpele 3.14.1 (`nxpele --help`):
# get-info, get-events, read-common-fuse and read-shadow-fuse. Every other
# command, an unknown one included, is refused (exit 2) before nxpele starts.
# The global options are nxpele's own: the ones taking a value take it as the
# next argument (-p PORT) or, in the long form, after "=" (--port=PORT); the
# flags are -v, -vv, -vvv, --verbose, --debug and --trace. Any other option
# form (an unknown option, --help, a value attached to a short option) is
# refused too, so a command name can never hide in an option value the wrapper
# did not parse. nxpele is the first one on PATH. The wrapper writes nothing
# and reaches no device itself.
set -euo pipefail

ALLOWED="get-info get-events read-common-fuse read-shadow-fuse"

refuse() {
	echo "nxpele-ro: refused: $*; allowed: $ALLOWED" >&2
	exit 2
}

args=("$@")
n=$#
i=0
cmd=
while [ "$i" -lt "$n" ]; do
	a=${args[$i]}
	case "$a" in
	-t | --timeout | -p | --port | -u | --usb | -l | --lpcusbsio | -b | --buspal | --uboot-prompt | \
		-d | --device | --buffer-addr | --buffer-size | --fb-addr | --fb-size | -f | --family)
		[ $((i + 1)) -lt "$n" ] || refuse "$a needs a value"
		i=$((i + 2))
		;;
	--timeout=* | --port=* | --usb=* | --lpcusbsio=* | --buspal=* | --uboot-prompt=* | --device=* | \
		--buffer-addr=* | --buffer-size=* | --fb-addr=* | --fb-size=* | --family=*)
		i=$((i + 1))
		;;
	-v | -vv | -vvv | --verbose | --debug | --trace)
		i=$((i + 1))
		;;
	-*) refuse "option $a is not one the wrapper parses" ;;
	*)
		cmd=$a
		break
		;;
	esac
done
[ -n "$cmd" ] || refuse "no command"
case " $ALLOWED " in
*" $cmd "*) ;;
*) refuse "command $cmd is not a read" ;;
esac

nxpele=$(command -v nxpele) || {
	echo "nxpele-ro: no nxpele on PATH" >&2
	exit 2
}
exec "$nxpele" "$@"

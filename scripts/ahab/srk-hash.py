"""srk-hash.py: print the OEM (or the vendor) SRK table hash of an AHAB config.

Run by srk-hash-check.sh and boot-image.sh with the pinned SPSDK venv's python,
as `python -I srk-hash.py [--srk-set oem|nxp] <config.yaml>` from the directory
the config's relative paths resolve from. It loads the configuration with SPSDK
(no signing, no export, no fuse script) and prints the hash as upper-case hex
on one line.

The set is chosen by each container's srk_set, never by its position: with
--srk-set oem (the default) only srk_set oem containers count, with
--srk-set nxp only the vendor-set (srk_set nxp) ones. It fails closed (exit 1,
no output) when the config has no container of that set, or when the
containers of that set carry different SRK tables; an unknown set or a wrong
argument count is a usage error (exit 2).
"""

import sys

from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.config import Config

USAGE = "usage: srk-hash.py [--srk-set oem|nxp] <config.yaml>"
SETS = {"oem": "OEM", "nxp": "vendor"}


def main() -> int:
    args = sys.argv[1:]
    srk_set = "oem"
    if len(args) == 3 and args[0] == "--srk-set":
        srk_set = args[1]
        args = args[2:]
    if len(args) != 1 or srk_set not in SETS:
        print(USAGE, file=sys.stderr)
        return 2
    what = SETS[srk_set]
    image = AHABImage.load_from_config(Config.create_from_file(args[0]))
    chosen = [
        (k, c)
        for k, c in enumerate(image.ahab_containers)
        if c.flag_srk_set.name.lower() == srk_set
    ]
    if not chosen:
        print(
            "srk-hash.py: no container with srk_set %s: no %s SRK table hash" % (srk_set, what),
            file=sys.stderr,
        )
        return 1
    hashes = {c.get_srk_hash().hex().upper() for _, c in chosen}
    if len(hashes) != 1:
        print(
            "srk-hash.py: the %s containers %s carry %d different SRK tables: no single %s hash"
            % (what, ",".join(str(k) for k, _ in chosen), len(hashes), what),
            file=sys.stderr,
        )
        return 1
    print(hashes.pop())
    return 0


if __name__ == "__main__":
    sys.exit(main())

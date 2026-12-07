"""srk-hash.py: print the OEM SRK table hash of an AHAB config.

Run by srk-hash-check.sh with the pinned SPSDK venv's python, as
`python -I srk-hash.py <config.yaml>` from the work directory of that script.
It loads the configuration with SPSDK (no signing, no export, no fuse script)
and prints the hash as upper-case hex on one line.

The hash is the OEM table's: only containers with srk_set oem count, never a
vendor (nxp) container, whatever its position. It fails closed (exit 1, no
output) when the config has no OEM container, or when its OEM containers carry
different SRK tables.
"""

import sys

from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.config import Config


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: srk-hash.py <config.yaml>", file=sys.stderr)
        return 2
    image = AHABImage.load_from_config(Config.create_from_file(sys.argv[1]))
    oem = [
        (k, c)
        for k, c in enumerate(image.ahab_containers)
        if c.flag_srk_set.name.lower() == "oem"
    ]
    if not oem:
        print("srk-hash.py: no container with srk_set oem: no OEM SRK table hash", file=sys.stderr)
        return 1
    hashes = {c.get_srk_hash().hex().upper() for _, c in oem}
    if len(hashes) != 1:
        print(
            "srk-hash.py: the OEM containers %s carry %d different SRK tables: no single OEM hash"
            % (",".join(str(k) for k, _ in oem), len(hashes)),
            file=sys.stderr,
        )
        return 1
    print(hashes.pop())
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Extract AAVMF_CODE.fd from a Debian qemu-efi-aarch64 package.

Usage: extract-uefi-firmware.py <package.deb> <output.fd>
"""

import io
import pathlib
import sys
import tarfile


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)

    package = pathlib.Path(sys.argv[1])
    output = pathlib.Path(sys.argv[2])
    data = package.read_bytes()
    if not data.startswith(b"!<arch>\n"):
        raise SystemExit(f"{package}: not a Debian package")

    offset = 8
    payload = None
    while offset + 60 <= len(data):
        header = data[offset:offset + 60]
        name = header[:16].decode("ascii", "replace").strip().rstrip("/")
        size = int(header[48:58].decode("ascii").strip())
        offset += 60
        body = data[offset:offset + size]
        offset += size + (size % 2)
        if name.startswith("data.tar"):
            payload = body
            break

    if payload is None:
        raise SystemExit(f"{package}: no data.tar member")

    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:*") as archive:
        member = next(
            (item for item in archive.getmembers()
             if item.name.endswith("AAVMF_CODE.fd") and item.isfile()),
            None,
        )
        if member is None:
            raise SystemExit(f"{package}: AAVMF_CODE.fd not found")
        content = archive.extractfile(member)
        if content is None:
            raise SystemExit(f"{package}: AAVMF_CODE.fd is not readable")
        output.write_bytes(content.read())

    print(f"{output}: {output.stat().st_size} bytes")


if __name__ == "__main__":
    main()

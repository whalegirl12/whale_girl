"""Only deploy a complete snapshot of the public Whale Girl site."""
import hashlib
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile


def unpack(root):
    archive = root / "site.tar.gz"
    checksum = (root / "site.sha256").read_text(encoding="ascii").strip()
    if not re.fullmatch(r"[0-9a-f]{64}  site\.tar\.gz", checksum):
        raise ValueError("Invalid site checksum file")
    with archive.open("rb") as data:
        if hashlib.file_digest(data, "sha256").hexdigest() != checksum[:64]:
            raise ValueError("Inconsistent site snapshot")
    site = root / "site"
    site.mkdir()
    remaining = 64 * 1024 * 1024
    with tarfile.open(archive, "r:gz") as files:
        for i, entry in enumerate(files):
            path = PurePosixPath(entry.name)
            remaining -= entry.size
            if i >= 10000 or remaining < 0 or path.is_absolute() or ".." in path.parts:
                raise ValueError("Invalid site entry")
            if not entry.isdir() and not entry.isfile():
                raise ValueError("Site may only contain regular files and directories")
            files.extract(entry, site, filter="data")
    for name in ("index.html", "downloads/index.html", "updates/windows.json", "style.css"):
        if not (site / name).is_file() or not (site / name).stat().st_size:
            raise ValueError("Incomplete website")
    if (site / "CNAME").read_text(encoding="ascii").strip() != "wgirl.zyyc.cc":
        raise ValueError("Unexpected site domain")
    print("Verified public site", checksum[:64])


if __name__ == "__main__":
    unpack(Path(sys.argv[1]))

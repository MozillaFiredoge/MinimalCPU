"""Fetch the pinned RV32IMA Linux reference images into a local build directory."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import tarfile
import tempfile
from urllib.request import urlopen


RELEASE = "https://github.com/VladislavPerepelichnyi/Beresheet_core/releases/download/v0.1.0"
ARCHIVE = "compiled_Beresheet.tar"
ARCHIVE_HASH = "e2ec5a69f227252eb2a0b8cb282ec2ecec6a3924e8deae9d0fca113e545f30b6"
FILES = {
    "fw_dynamic.bin": "49e296532cac623d1c4aefa8e68c87525b5d9f5e472507cd209b7386a11ef1ad",
    "Image": "e78a71eb4068ac3d155fe8d392eb580c321fd385eb70b70ec114fd84333e73c3",
    "rootfs.gz": "e5041036c8ca88d9492aaaa5c4a7690fdc23c8ef020461ac59e10fd067ee9c4b",
}


def matches(path, digest):
    if not path.is_file():
        return False
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest() == digest


def prepare(directory):
    directory.mkdir(parents=True, exist_ok=True)
    if all(matches(directory / name, digest) for name, digest in FILES.items()):
        return
    archive = directory / ARCHIVE
    with tempfile.TemporaryDirectory(dir=directory) as temp:
        stage = Path(temp)
        if not matches(archive, ARCHIVE_HASH):
            print(f"Fetching {ARCHIVE} from release v0.1.0", flush=True)
            with urlopen(f"{RELEASE}/{ARCHIVE}", timeout=60) as src, (stage / ARCHIVE).open("wb") as dst:
                shutil.copyfileobj(src, dst)
            if not matches(stage / ARCHIVE, ARCHIVE_HASH):
                raise RuntimeError("release archive SHA-256 mismatch")
            os.replace(stage / ARCHIVE, archive)
        with tarfile.open(archive) as bundle:
            for name, digest in FILES.items():
                member = bundle.getmember("compiled_binaries/" + name)
                if not member.isfile():
                    raise ValueError(f"expected a regular file for {name}")
                with bundle.extractfile(member) as src, (stage / name).open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                if not matches(stage / name, digest):
                    raise RuntimeError(f"{name} SHA-256 mismatch")
        for name in FILES:
            os.replace(stage / name, directory / name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    prepare(parser.parse_args().directory)

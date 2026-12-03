#!/usr/bin/env python3
"""Publish the TransLyric package variants to the flat APT repository."""

from datetime import datetime, timezone
from email.utils import format_datetime
import bz2
import fcntl
import gzip
import hashlib
import lzma
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


PACKAGE = "com.akeboshi.translyrics"
ARCHITECTURES = {"iphoneos-arm", "iphoneos-arm64", "iphoneos-arm64e"}
PACKAGE_NAME = re.compile(r"com\.akeboshi\.translyrics_[0-9][0-9A-Za-z.+:~-]*_iphoneos-arm(?:64e?)?\.deb")
MAX_PACKAGE_SIZE = 10 * 1024 * 1024


def read_packages(directory):
    packages = {}
    version = None
    with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as archive:
        for member in archive:
            if (not member.isfile() or not PACKAGE_NAME.fullmatch(member.name)
                    or not 0 < member.size <= MAX_PACKAGE_SIZE or len(packages) >= len(ARCHITECTURES)):
                raise ValueError("The upload must contain only the three TransLyric .deb files.")
            path = directory / member.name
            with archive.extractfile(member) as source, path.open("xb") as output:
                shutil.copyfileobj(source, output)
            fields = [subprocess.check_output(["dpkg-deb", "-f", path, field], text=True).strip()
                      for field in ("Package", "Version", "Architecture")]
            package, package_version, architecture = fields
            if (package != PACKAGE or architecture not in ARCHITECTURES or architecture in packages
                    or path.name != f"{PACKAGE}_{package_version}_{architecture}.deb"
                    or (version is not None and package_version != version)):
                raise ValueError("Package identity, architecture, or version did not match the upload.")
            version = package_version
            packages[architecture] = path
    if packages.keys() != ARCHITECTURES:
        raise ValueError("The rootful, rootless, and RootHide packages are required.")
    return version, packages


def write_indexes(snapshot, pool):
    content = subprocess.check_output(
        ["dpkg-scanpackages", "--multiversion", "debs", "/dev/null"],
        cwd=snapshot,
    )
    indexes = {
        "Packages": content,
        "Packages.gz": gzip.compress(content, mtime=0),
        "Packages.bz2": bz2.compress(content),
        "Packages.xz": lzma.compress(content),
    }
    release = [
        "Origin: rick's repo",
        "Label: rick's repo",
        "Suite: stable",
        "Codename: stable",
        "Components: main",
        "Architectures: " + " ".join(sorted(ARCHITECTURES)),
        "Description: Rick's packages for iOS",
        "Date: " + format_datetime(datetime.now(timezone.utc), usegmt=True),
        "Acquire-By-Hash: yes",
    ]
    for name, data in indexes.items():
        (snapshot / name).write_bytes(data)
    for field, algorithm in (("MD5Sum", "md5"), ("SHA1", "sha1"), ("SHA256", "sha256"), ("SHA512", "sha512")):
        release.append(field + ":")
        for name, data in indexes.items():
            digest = hashlib.new(algorithm, data).hexdigest()
            release.append(f" {digest} {len(data)} {name}")
            if field in {"SHA256", "SHA512"}:
                by_hash = pool / "by-hash" / field / digest
                by_hash.parent.mkdir(parents=True, exist_ok=True)
                if not by_hash.exists():
                    os.link(snapshot / name, by_hash)
    (snapshot / "Release").write_text("\n".join(release) + "\n", encoding="utf-8")


def publish(repository, version, packages):
    current = repository / "current"
    if current.is_symlink():
        latest = (current / ".version").read_text(encoding="utf-8").strip()
        if subprocess.run(["dpkg", "--compare-versions", version, "le", latest]).returncode == 0:
            print(f"Repository already serves {latest}. Skipping {version}.")
            return
    pool = repository / "pool"
    debs = pool / "debs"
    debs.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="stage-", dir=repository) as working:
        snapshot = Path(working) / "index"
        snapshot.mkdir()
        (snapshot / "debs").mkdir()
        for package in packages.values():
            destination = debs / package.name
            if destination.exists():
                if destination.read_bytes() != package.read_bytes():
                    raise ValueError(f"An immutable package already exists for {package.name}.")
            else:
                package.chmod(0o644)
                os.link(package, destination)
            os.link(destination, snapshot / "debs" / package.name)
        write_indexes(snapshot, pool)
        shutil.rmtree(snapshot / "debs")
        (snapshot / ".version").write_text(version + "\n", encoding="utf-8")
        published = repository / f"index-{version}-{Path(working).name.removeprefix('stage-')}"
        snapshot.rename(published)
        next_link = Path(working) / "current"
        next_link.symlink_to(published.name)
        next_link.replace(current)
    print(f"Published {version} for rootful, rootless, and RootHide.")


def main():
    repository = Path(sys.argv[1]).resolve(strict=True)
    os.umask(0o022)
    with tempfile.TemporaryDirectory(prefix="upload-", dir=repository) as upload:
        version, packages = read_packages(Path(upload))
        with (repository / "publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            publish(repository, version, packages)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError, tarfile.TarError) as error:
        sys.exit(f"Could not publish packages: {error}")

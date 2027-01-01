#!/usr/bin/env python3
"""The place from which apt, dnf and zypper get new versions.

  linux.py pack <folder with the .deb and .rpm> <archive>
      writes the lists that they read, needs apt-utils and createrepo-c
  linux.py sign [--key <file>] <archive>
      signs them with the key from tool/updates/key.sh
  linux.py certificate [--key <file>]
      prints its public part for linux/packaging/punktir.asc
  linux.py unpack <archive> <certificate> <folder>
      checks the signatures and the packages in the folder, needs gpgv

The first one runs when a release is built, the second one on the Mac of the one
who publishes it, see tool/release.sh. The last one puts everything where GitHub
Pages takes it from, see .github/workflows/packages.yml. Nobody without the key
can change a package or a list on the way, the systems check both.
"""

import argparse
import gzip
import hashlib
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
from email.utils import formatdate
from xml.etree import ElementTree

import openpgp
from signing import Key

REPO = "{http://linux.duke.edu/metadata/repo}"
COMMON = "{http://linux.duke.edu/metadata/common}"
# Where apt looks for the lists.
DIST = os.path.join("deb", "dists", "stable")
AMD64 = "main/binary-amd64"


def read(*path):
    with open(os.path.join(*path), "rb") as file:
        return file.read()


def write(data, *path):
    path = os.path.join(*path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as file:
        file.write(data.encode() if isinstance(data, str) else data)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def save(folder, archive):
    with tarfile.open(archive, "w:gz") as file:
        for name in sorted(os.listdir(folder)):
            file.add(os.path.join(folder, name), name)


def load(archive, folder):
    with tarfile.open(archive) as file:
        for entry in file:
            parts = entry.name.split("/")
            if entry.isdir():
                continue
            # Nothing may land beside the folder.
            if not entry.isfile() or parts[0] not in ("deb", "rpm") or ".." in parts:
                sys.exit(f"{archive} has something strange in it: {entry.name}")
            write(file.extractfile(entry).read(), folder, *parts)


def pack(source, archive):
    names = os.listdir(source)
    (deb,) = [name for name in names if name.endswith(".deb")]
    (rpm,) = [name for name in names if name.endswith(".rpm")]
    with tempfile.TemporaryDirectory() as work:
        for kind, name in (("deb", deb), ("rpm", rpm)):
            os.makedirs(os.path.join(work, kind))
            shutil.copy(os.path.join(source, name), os.path.join(work, kind, name))

        packages = subprocess.run(
            ["apt-ftparchive", "packages", "."],
            cwd=os.path.join(work, "deb"), check=True, stdout=subprocess.PIPE,
        ).stdout
        # No “./” in front of the name.
        packages = packages.replace(b"Filename: ./", b"Filename: ")
        files = {"Packages": packages, "Packages.gz": gzip.compress(packages, mtime=0)}
        for name, data in files.items():
            write(data, work, DIST, AMD64, name)
            # A new list with the old packages for a moment does not harm then.
            write(data, work, DIST, AMD64, "by-hash", "SHA256", sha256(data))
        write(
            "Origin: Punktir\nLabel: Punktir\nSuite: stable\nCodename: punktir\n"
            f"Date: {formatdate(usegmt=True).replace('GMT', 'UTC')}\n"
            "Architectures: amd64\nComponents: main\nAcquire-By-Hash: yes\n"
            "Description: Native editor for Penpot files\nSHA256:\n"
            + "".join(f" {sha256(data)} {len(data)} {AMD64}/{name}\n" for name, data in files.items()),
            work, DIST, "Release",
        )

        # Only what every version can read.
        subprocess.run(
            ["createrepo_c", "--quiet", "--no-database", "--general-compress-type=gz", "."],
            cwd=os.path.join(work, "rpm"), check=True,
        )
        os.remove(os.path.join(work, "deb", deb))
        os.remove(os.path.join(work, "rpm", rpm))
        save(work, archive)


def sign(archive, key):
    signer = openpgp.Signer(key.public, key.sign)
    with tempfile.TemporaryDirectory() as work:
        load(archive, work)
        write(signer.clear(read(work, DIST, "Release").decode()), work, DIST, "InRelease")
        mark = read(work, "rpm", "repodata", "repomd.xml")
        write(signer.detached(mark), work, "rpm", "repodata", "repomd.xml.asc")
        save(work, archive)


def unpack(archive, certificate, folder):
    """The folder has `deb/` and `rpm/` with the packages."""
    key = read(certificate).decode()
    with tempfile.TemporaryDirectory() as work:
        load(archive, work)

        def verify(*files, into=None):
            output = ["--output", os.path.join(work, into)] if into else []
            done = subprocess.run(
                ["gpgv", "--keyring", os.path.join(work, "key"), *output]
                + [os.path.join(work, file) for file in files],
                capture_output=True, text=True,
            )
            if done.returncode:
                sys.exit(f"{files[0]} is not signed with {certificate}:\n{done.stderr}")

        if not os.path.exists(os.path.join(work, DIST, "InRelease")):
            sys.exit(f"{archive} is not signed yet, see docs/ci.md")
        write(openpgp.unarmor(key), work, "key")
        verify(f"{DIST}/InRelease", into="signed")
        verify("rpm/repodata/repomd.xml.asc", "rpm/repodata/repomd.xml")

        # From the signed lists to the packages themselves.
        expect = {}
        for line in read(work, "signed").decode().split("SHA256:\n")[1].splitlines():
            digest, size, name = line.split()
            expect[os.path.join(work, DIST, name)] = digest
        for line in read(work, DIST, AMD64, "Packages").decode().splitlines():
            if line.startswith("Filename: "):
                package = os.path.join(folder, "deb", line.split(": ")[1])
            elif line.startswith("SHA256: "):
                expect[package] = line.split(": ")[1]
        for data in ElementTree.parse(os.path.join(work, "rpm/repodata/repomd.xml")).iter(f"{REPO}data"):
            path = os.path.join(work, "rpm", data.find(f"{REPO}location").get("href"))
            expect[path] = data.find(f"{REPO}checksum").text
            if data.get("type") == "primary":
                primary = ElementTree.fromstring(gzip.decompress(read(path)))
        for package in primary.iter(f"{COMMON}package"):
            path = os.path.join(folder, "rpm", package.find(f"{COMMON}location").get("href"))
            expect[path] = package.find(f"{COMMON}checksum").text
        for path, digest in expect.items():
            if sha256(read(path)) != digest:
                sys.exit(f"{path} is not the one that was signed")

        for kind in ("deb", "rpm"):
            shutil.copytree(os.path.join(work, kind), os.path.join(folder, kind), dirs_exist_ok=True)
    write(key, folder, "punktir.asc")
    # zypper offers the key that lies here.
    write(key, folder, "rpm", "repodata", "repomd.xml.key")


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--key", help="file with a secret key, for tests")
    parser.add_argument("action", choices=["pack", "sign", "certificate", "unpack"])
    parser.add_argument("paths", nargs="*")
    args = parser.parse_intermixed_args()
    if args.action == "pack":
        pack(*args.paths)
    elif args.action == "unpack":
        unpack(*args.paths)
    elif args.action == "sign":
        sign(*args.paths, Key(args.key))
    else:
        key = Key(args.key)
        print(openpgp.Signer(key.public, key.sign).certificate(), end="")


if __name__ == "__main__":
    main()

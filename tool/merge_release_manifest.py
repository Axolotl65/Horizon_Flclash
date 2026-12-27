#!/usr/bin/env python3
"""Verify local build inputs and stage a three-platform release. No network access."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ANDROID_CERT = "2f6eb819959978649a228e062f7a1cd6d735d4c40931b2fcbe43c8b4619e8978"
TARGETS = {"android": ("arm64", "apk"), "linux": ("amd64", "AppImage"), "macos": ("arm64", "dmg")}


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        result = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
        return result.hexdigest()


def read_part(directory: Path, platform: str, build: dict) -> dict:
    if json.loads((directory / "build.json").read_text()) != build:
        raise ValueError(f"{directory}: wrong tag, commit or build number")
    version = build["tag"][1:]
    arch, extension = TARGETS[platform]
    name = f"FlClash-{version}-{platform}-{arch}.{extension}"
    checksums = f"FlClash-{version}-SHA256SUMS"
    manifest = json.loads((directory / "manifest.json").read_text())
    if manifest["checksums"] != checksums or len(manifest["artifacts"]) != 1:
        raise ValueError(f"{directory}: expected exactly one {platform} artifact")
    entry = manifest["artifacts"][0]
    path = directory / name
    expected = dict(name=name, line="dev", channel="stable", os=platform, arch=arch,
                    version=version, commit=build["commit"], form=None,
                    size=path.stat().st_size, sha256=digest(path))
    if not expected["size"] or entry != expected:
        raise ValueError(f"{directory}: incorrect metadata or bytes for {name}")
    if (directory / checksums).read_text() != f"{entry['sha256']}  {name}\n":
        raise ValueError(f"{directory}: incorrect checksum list")
    return entry


def apk_payload(path: Path) -> dict:
    result = {}
    with zipfile.ZipFile(path) as archive:
        for item in archive.infolist():
            name = item.filename
            if re.fullmatch(r"META-INF/(?:MANIFEST\.MF|[^/]+\.(?:SF|RSA|DSA|EC))", name, re.I):
                continue
            if name in result:
                raise ValueError(f"duplicate APK member: {name}")
            result[name] = hashlib.sha256(archive.read(item)).digest()
    return result


def finalize(args):
    build = dict(tag=args.tag, commit=args.commit, build_number=args.build_number)
    if not re.fullmatch(r"v\d+\.\d+\.\d+-horizon\.\d+", args.tag) or not re.fullmatch(
            r"[a-f0-9]{40}", args.commit):
        raise ValueError("expected release tag and full commit SHA")
    if not 2026122011 <= int(args.build_number) <= 2100000000 - 2000:
        raise ValueError("invalid base build number")
    entries = []
    sources = {}
    for platform in TARGETS:
        directory = getattr(args, platform)
        entry = read_part(directory, platform, build)
        source = directory / entry["name"]
        if platform == "android":
            report = subprocess.check_output(
                [args.apksigner, "verify", "--print-certs", args.signed_apk], text=True)
            certs = re.findall(r"^Signer #\d+ certificate SHA-256 digest: (\w+)$", report, re.M)
            if certs != [ANDROID_CERT]:
                raise ValueError("unexpected Android signing identity")
            if apk_payload(source) != apk_payload(args.signed_apk):
                raise ValueError("signed APK payload differs from the CI build")
            source = args.signed_apk
            entry.update(sha256=digest(source), size=source.stat().st_size)
        entries.append(entry)
        sources[entry["name"]] = source
    checksums = f"FlClash-{args.tag[1:]}-SHA256SUMS"
    args.dist.mkdir(parents=True, exist_ok=False)
    for name, source in sources.items():
        shutil.copyfile(source, args.dist / name)
    (args.dist / checksums).write_text("".join(f"{e['sha256']}  {e['name']}\n" for e in entries))
    (args.dist / "manifest.json").write_text(
        json.dumps(dict(checksums=checksums, artifacts=entries), indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["finalize"])
    for flag in ("tag", "commit", "build-number"):
        parser.add_argument("--" + flag, required=True)
    for flag in (*TARGETS, "signed-apk", "dist"):
        parser.add_argument("--" + flag, type=Path, required=True)
    parser.add_argument("--apksigner", default="apksigner")
    try:
        finalize(parser.parse_args())
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit(f"Release verification failed: {error}")

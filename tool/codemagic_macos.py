#!/usr/bin/env python3
"""Build a tag on Codemagic and verify its macOS candidate for Actions."""

import http.client
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time
from urllib.parse import urlsplit
from urllib.request import urlopen
from zipfile import BadZipFile, ZipFile

from merge_release_manifest import read_part

WORKFLOW = "macos-arm64-cached"


def api(token, path, payload=None):
    # Never follow redirects with the personal token or log a response body.
    conn = http.client.HTTPSConnection("codemagic.io", timeout=30)
    try:
        method = "GET" if payload is None else "POST"
        conn.request(method, "/api/v3/" + path,
                     body=None if payload is None else json.dumps(payload),
                     headers={"x-auth-token": token, "Content-Type": "application/json"})
        response = conn.getresponse()
        if method == "GET" and (response.status == 429 or response.status >= 500):
            raise ConnectionError(f"HTTP {response.status}")
        if response.status != (200 if method == "GET" else 202):
            raise ValueError(f"Codemagic {method} returned HTTP {response.status}")
        return json.load(response)["data"]
    finally:
        conn.close()


def build_candidate(app, token, expected):
    if not re.fullmatch(r"[0-9a-f]{24}", app) or not token or not token.isprintable():
        raise ValueError("Configure CODEMAGIC_APP_ID and CODEMAGIC_API_TOKEN in the codemagic environment")
    # A lost POST response may already have started a billable build. Do not replay it.
    started = api(token, f"apps/{app}/builds", {
        "workflow_id": WORKFLOW, "tag": expected["tag"],
        "inputs": {"expected_commit": expected["commit"]},
        "environment": {"variables": {"EXPECTED_TAG": expected["tag"]}},
    })
    build_id = started["id"]
    if not re.fullmatch(r"[0-9a-f]{24}", build_id):
        raise ValueError("Invalid Codemagic build ID")
    print(f"Codemagic build {build_id}")
    deadline = time.monotonic() + 50 * 60
    previous = None
    failures = 0
    while time.monotonic() < deadline:
        try:
            result = api(token, f"builds/{build_id}")
        except (OSError, http.client.HTTPException):
            failures += 1
            if failures >= 3:
                raise
            print("Could not read status, polling the same build again.")
            time.sleep(20)
            continue
        failures = 0
        status = result["status"]
        if status != previous:
            print(f"Codemagic status: {status}")
            previous = status
        if status == "finished":
            break
        if status in ("failed", "canceled", "timeout", "skipped"):
            raise ValueError(f"Codemagic build {status}")
        time.sleep(20)
    else:
        raise ValueError("Timed out waiting for Codemagic. Check the build before retrying.")

    if (result["id"] != build_id or result["app_id"] != app or
            result["workflow"]["id"] != WORKFLOW or result["tag"] != expected["tag"] or
            result["commit"]["hash"] != expected["commit"]):
        raise ValueError("Codemagic build does not match the requested app, workflow, tag and commit")
    archives = [item for item in result["artifacts"] if item["name"].endswith(".zip")]
    if len(archives) != 1:
        raise ValueError("Expected one Codemagic artifact ZIP")
    return archives[0]["short_lived_download_url"]


def collect(url, expected, out):
    if urlsplit(url).scheme != "https":
        raise ValueError("Expected an HTTPS artifact URL")
    version = expected["tag"][1:]
    files = ("build.json", "manifest.json", f"FlClash-{version}-SHA256SUMS",
             f"FlClash-{version}-macos-arm64.dmg")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        candidate = Path(tmp) / "candidate"
        candidate.mkdir()
        # Only the short-lived URL goes to the artifact host, never x-auth-token.
        with tempfile.TemporaryFile() as stream:
            with urlopen(url, timeout=120) as response:
                shutil.copyfileobj(response, stream)
            with ZipFile(stream) as archive:
                members = [entry.filename for entry in archive.infolist() if not entry.is_dir()]
                if sorted(members) != sorted("candidate/" + name for name in files):
                    raise ValueError("Unexpected or duplicate files in Codemagic ZIP")
                for name in files:
                    with archive.open("candidate/" + name) as src, (candidate / name).open("xb") as dst:
                        shutil.copyfileobj(src, dst)
        entry = read_part(candidate, "macos", expected)
        candidate.rename(out)
        print(f"Verified {entry['name']} ({entry['sha256']})")


if __name__ == "__main__":
    expected = dict(tag=os.environ["TAG"], commit=os.environ["GITHUB_SHA"],
                    build_number=os.environ["BUILD_NUMBER"])
    try:
        url = build_candidate(os.environ["CODEMAGIC_APP_ID"], os.environ.pop("CODEMAGIC_API_TOKEN"), expected)
        collect(url, expected, Path("dist/macos"))
    except (OSError, http.client.HTTPException, BadZipFile, KeyError, TypeError, json.JSONDecodeError) as exc:
        sys.exit(f"Codemagic request or archive failed ({type(exc).__name__}). Check the build before retrying.")
    except ValueError as exc:
        sys.exit(str(exc))

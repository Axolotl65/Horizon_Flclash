import argparse
import io
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import zipfile

from codemagic_macos import WORKFLOW, build_candidate, collect
from merge_release_manifest import ANDROID_CERT, TARGETS, digest, finalize, read_part


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        root = Path(work.name)
        self.build = dict(tag="v0.9.5-horizon.14", commit="a" * 40, build_number="2026122011")
        self.args = argparse.Namespace(**self.build, dist=root / "out", signed_apk=root / "signed.apk",
                                       apksigner="apksigner")
        for os, (arch, ext) in TARGETS.items():
            directory = root / os
            directory.mkdir()
            setattr(self.args, os, directory)
            (directory / "build.json").write_text(json.dumps(self.build))
            version = self.args.tag[1:]
            name = f"FlClash-{version}-{os}-{arch}.{ext}"
            path = directory / name
            if os == "android":
                for apk in (path, self.args.signed_apk):
                    with zipfile.ZipFile(apk, "w") as archive:
                        archive.writestr("classes.dex", "code")
                        if apk == self.args.signed_apk:
                            archive.writestr("META-INF/CERT.RSA", "fixture")
            else:
                path.write_text(name)
            sums = f"FlClash-{version}-SHA256SUMS"
            (directory / sums).write_text(f"{digest(path)}  {name}\n")
            entry = dict(name=name, os=os, arch=arch, line="dev", channel="stable", form=None,
                         size=path.stat().st_size, version=version, sha256=digest(path), commit=self.args.commit)
            (directory / "manifest.json").write_text(json.dumps(dict(checksums=sums, artifacts=[entry])))

    @patch("subprocess.check_output", return_value=f"Signer #1 certificate SHA-256 digest: {ANDROID_CERT}\n")
    def test_three_platforms_and_signed_bytes(self, _):
        finalize(self.args)
        entries = json.loads((self.args.dist / "manifest.json").read_text())["artifacts"]
        self.assertEqual([e["os"] for e in entries], ["android", "linux", "macos"])
        self.assertEqual(entries[0]["sha256"], digest(self.args.signed_apk))
        with zipfile.ZipFile(self.args.signed_apk, "a") as archive:
            archive.writestr("extra.dex", "unexpected")
        with self.assertRaisesRegex(ValueError, "payload"):
            finalize(self.args)

    def test_wrong_commit_or_bytes(self):
        with self.assertRaisesRegex(ValueError, "commit"):
            read_part(self.args.linux, "linux", dict(self.build, commit="b" * 40))
        next(self.args.linux.glob("*.AppImage")).write_text("damaged")
        with self.assertRaisesRegex(ValueError, "bytes"):
            read_part(self.args.linux, "linux", self.build)

    def test_missing_or_duplicate_macos(self):
        path = self.args.macos / "manifest.json"
        manifest = json.loads(path.read_text())
        for count in (0, 2):
            path.write_text(json.dumps(dict(manifest, artifacts=manifest["artifacts"] * count)))
            with self.assertRaisesRegex(ValueError, "exactly one"):
                read_part(self.args.macos, "macos", self.build)

    @patch("codemagic_macos.time.sleep")
    @patch("codemagic_macos.api")
    def test_macos_poll_is_bound_to_one_tag_build(self, api, sleep):
        app, run = "1" * 24, "2" * 24
        url = "https://example.test/artifact.zip"
        result = dict(status="finished", app_id=app, id=run, workflow=dict(id=WORKFLOW),
                      tag=self.build["tag"], commit=dict(hash=self.build["commit"]),
                      artifacts=[dict(name="candidate.zip", short_lived_download_url=url)])
        api.side_effect = [dict(id=run), ConnectionError(), dict(status="building"), result]
        self.assertEqual(build_candidate(app, "fixture", self.build), url)
        start, *polls = [call.args for call in api.call_args_list]
        self.assertEqual(start[2]["tag"], self.build["tag"])
        self.assertEqual(start[2]["inputs"]["expected_commit"], self.build["commit"])
        self.assertEqual(polls, [("fixture", f"builds/{run}")] * 3)
        for wrong in (dict(status="failed"), dict(result, commit=dict(hash="b" * 40)),
                      dict(result, tag="other"), dict(result, artifacts=[])):
            api.side_effect = [dict(id=run), wrong]
            with self.assertRaises(ValueError):
                build_candidate(app, "fixture", self.build)

    @patch("codemagic_macos.urlopen")
    def test_macos_zip_checked_before_upload(self, download):
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, "w") as zip_file:
            for path in self.args.macos.iterdir():
                zip_file.write(path, "candidate/" + path.name)
        url = "https://example.test/artifact.zip"
        download.side_effect = [io.BytesIO(archive.getvalue()) for _ in range(2)]
        with self.assertRaisesRegex(ValueError, "commit"):
            collect(url, dict(self.build, commit="b" * 40), self.args.dist)
        self.assertFalse(self.args.dist.exists())
        collect(url, self.build, self.args.dist)
        download.assert_called_with(url, timeout=120)
        self.assertEqual(read_part(self.args.dist, "macos", self.build)["arch"], "arm64")

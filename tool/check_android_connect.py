"""Check Android link routing and backup policy on the decoded app manifest."""

import re
import subprocess
import sys
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"


def check(apk, analyzer, aapt2):
    def decode(*args):
        return ET.fromstring(subprocess.check_output([analyzer, *args, apk]))

    manifest = decode("manifest", "print")
    app = manifest.find("application")
    activity = next((item for item in app.findall("activity")
                     if item.get(ANDROID + "name") in {".MainActivity", "com.follow.clash.MainActivity"}), None)
    # apkanalyzer prints the compiled launchMode enum as a decimal integer.
    if (activity is None or activity.get(ANDROID + "exported") != "true"
            or activity.get(ANDROID + "launchMode") not in {"1", "singleTop"}):
        raise ValueError("MainActivity must receive browser links in singleTop mode")

    handlers = []
    for intent in activity.findall("intent-filter"):
        schemes = {item.get(ANDROID + "scheme") for item in intent.findall("data")} - {None}
        if "flclash-sub" not in schemes:
            continue
        hosts = {item.get(ANDROID + "host") for item in intent.findall("data")} - {None}
        actions = {item.get(ANDROID + "name") for item in intent.findall("action")}
        categories = {item.get(ANDROID + "name") for item in intent.findall("category")}
        if ("android.intent.action.VIEW" not in actions
                or not {"android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"} <= categories):
            raise ValueError("Subscription links must be browsable")
        handlers.append((schemes, hosts))
    if handlers != [({"flclash-sub"}, {"connect", "return"})]:
        raise ValueError("Keep connect and return separate from install-config")

    # Resource shrinking can rename files. Follow the IDs in the packaged manifest.
    table = subprocess.check_output([aapt2, "dump", "resources", apk], text=True)
    files = dict(re.findall(
        r"resource (0x[0-9a-f]+) xml/\S+\s+\(\) \(file\) (\S+) type=XML", table))
    required = {prefix + "flclash_subscription.xml" for prefix in (
        "", "FlutterSecureKeyStorage:", "FlutterSecureStorageConfiguration:")}
    for attr, tag, sections in (
        ("fullBackupContent", "full-backup-content", ["."]),
        ("dataExtractionRules", "data-extraction-rules", ["cloud-backup", "device-transfer"]),
    ):
        ref = app.get(ANDROID + attr, "").removeprefix("@ref/")
        if ref not in files:
            raise ValueError(f"Unresolved {attr} in Android manifest")
        policy = decode("resources", "xml", "--file", files[ref])
        if policy.tag != tag:
            raise ValueError(f"Unexpected root in {attr}")
        for section in sections:
            excluded = {entry.get("path") for entry in policy.findall(section + "/exclude")
                        if entry.get("domain") == "sharedpref"}
            if not required <= excluded:
                raise ValueError(f"Incomplete credential exclusions in {attr} {section}")


if __name__ == "__main__":
    check(*sys.argv[1:])

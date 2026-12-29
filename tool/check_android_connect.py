"""Check Android link routing and backup policy on the decoded app manifest."""

from pathlib import Path
import sys
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"
RES = Path(__file__).resolve().parents[1] / "android/app/src/main/res/xml"


def check(manifest):
    app = manifest.find("application")
    activity = next((item for item in app.findall("activity")
                     if item.get(ANDROID + "name") in {".MainActivity", "com.follow.clash.MainActivity"}), None)
    if (activity is None or activity.get(ANDROID + "exported") != "true"
            or activity.get(ANDROID + "launchMode") != "singleTop"):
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

    required = {prefix + "flclash_subscription.xml" for prefix in (
        "", "FlutterSecureKeyStorage:", "FlutterSecureStorageConfiguration:")}
    for attr, resource, sections in (
        ("fullBackupContent", "subscription_backup", ["."]),
        ("dataExtractionRules", "subscription_transfer", ["cloud-backup", "device-transfer"]),
    ):
        if app.get(ANDROID + attr) != "@xml/" + resource:
            raise ValueError(f"Missing {resource} in Android manifest")
        policy = ET.parse(RES / (resource + ".xml"))
        for section in sections:
            excluded = {entry.get("path") for entry in policy.findall(section + "/exclude")
                        if entry.get("domain") == "sharedpref"}
            if not required <= excluded:
                raise ValueError(f"Incomplete credential exclusions in {resource} {section}")


if __name__ == "__main__":
    check(ET.parse(sys.stdin.buffer))

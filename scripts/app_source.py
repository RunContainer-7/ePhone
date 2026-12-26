#!/usr/bin/env python3
"""Write docs/source.json, the AltStore and SideStore source for ePhone.

Usage:
  python3 scripts/app_source.py --ipa dist/ePhone-adhoc.ipa \
      --download-url https://github.com/ePhone-ios/ePhone/releases/download/<tag>/<file>.ipa \
      --date 2026-12-26T12:27:09Z [--out docs/source.json]

The version, build number, minimum iOS version and privacy permissions come
from Payload/ePhone.app/Info.plist inside the IPA. Each version entry carries
the IPA size and SHA-256, and the version notes also end with the SHA-256.
The file uses source format version 2, so SideStore checks the listed
permissions against the IPA. If the output file already exists, its version
list is kept and the entry for this build is added or replaced at the top,
because AltStore treats the first version as the latest one.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import zipfile
from pathlib import Path

from release_notes import build_notes

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT = ROOT / "docs" / "source.json"
SITE = "https://ephone-ios.github.io/ePhone"
ICON_URL = SITE + "/assets/icon.png"
BUNDLE_ID = "com.ephone.app"
# The IPA is ad-hoc signed with get-task-allow (see the signing step in
# .github/workflows/build-ipa.yml). AltStore and SideStore refuse an app whose
# permissions are not listed here, so keep this in sync with the signing step.
ENTITLEMENTS = ["get-task-allow"]
MAX_VERSIONS = 20

SOURCE_NAME = "ePhone"
SOURCE_IDENTIFIER = "com.ephone.source"
SOURCE_SUBTITLE = "Virtual phones on your iPhone"
SOURCE_DESCRIPTION = (
    "The official source for ePhone, a free app for iPhone and iPad that runs "
    "virtual phones on your screen. Every build comes from the GitHub Releases "
    "of https://github.com/ePhone-ios/ePhone."
)
APP_SUBTITLE = "Run virtual phones on your iPhone or iPad."
APP_DESCRIPTION = (
    "ePhone runs virtual phones right on your screen. Pick a brand tile, tap "
    "Download, and ePhone fetches, checks and unpacks the phone files inside a "
    "phone body.\n\n"
    "The 16 tiles include iPhone OS 3.1.3 on a virtual iPhone 3G, Android "
    "(LineageOS 24), Xubit with QuantumOS, Linux, Windows Phone, Palm webOS and "
    "BlackBerry 10.\n\n"
    "ePhone's own code is free software under GPL-3.0-or-later. It needs iOS "
    "15.0 or later. Docs and help: https://ephone-ios.github.io/ePhone/"
)
TINT_COLOR = "#86FF75"
CATEGORY = "utilities"


def read_info(ipa: Path) -> dict:
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read("Payload/ePhone.app/Info.plist"))
    if str(info.get("CFBundleIdentifier") or "") != BUNDLE_ID:
        raise SystemExit(f"unexpected bundle identifier: {info.get('CFBundleIdentifier')!r}")
    if not info.get("CFBundleShortVersionString") or not info.get("CFBundleVersion"):
        raise SystemExit("Info.plist has no version or build number")
    return info


def privacy_permissions(info: dict) -> dict[str, str]:
    return {
        key: str(value)
        for key, value in sorted(info.items())
        if key.startswith("NS") and "UsageDescription" in key
    }


def build_source(
    info: dict,
    ipa: Path,
    download_url: str,
    date: str,
    old_versions: list,
) -> dict:
    version = str(info["CFBundleShortVersionString"]).strip()
    build = str(info["CFBundleVersion"]).strip()
    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    notes = build_notes(build).strip() or f"ePhone {version}, build {build}. Notes: {SITE}/download/"
    entry: dict = {
        "version": version,
        "buildVersion": build,
        "date": date,
        "localizedDescription": f"{notes}\n\nSHA-256: `{digest}`",
        "downloadURL": download_url,
        "size": ipa.stat().st_size,
        "sha256": digest,
    }
    min_os = info.get("MinimumOSVersion")
    if min_os:
        entry["minOSVersion"] = str(min_os)

    versions = [entry]
    for old in old_versions:
        if not isinstance(old, dict):
            continue
        same = old.get("version") == version and str(old.get("buildVersion")) == build
        if not same:
            versions.append(old)

    app = {
        "name": SOURCE_NAME,
        "bundleIdentifier": BUNDLE_ID,
        "developerName": SOURCE_NAME,
        "subtitle": APP_SUBTITLE,
        "localizedDescription": APP_DESCRIPTION,
        "iconURL": ICON_URL,
        "tintColor": TINT_COLOR,
        "category": CATEGORY,
        "versions": versions[:MAX_VERSIONS],
        "appPermissions": {
            "entitlements": ENTITLEMENTS,
            "privacy": privacy_permissions(info),
        },
    }
    return {
        "name": SOURCE_NAME,
        "identifier": SOURCE_IDENTIFIER,
        "version": 2,
        "subtitle": SOURCE_SUBTITLE,
        "description": SOURCE_DESCRIPTION,
        "iconURL": ICON_URL,
        "website": SITE + "/",
        "tintColor": TINT_COLOR,
        "nsfw": False,
        "featuredApps": [BUNDLE_ID],
        "apps": [app],
        "news": [],
    }


def old_versions_from(path: Path) -> list:
    if not path.exists():
        return []
    try:
        source = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    if not isinstance(source, dict):
        return []
    for app in source.get("apps") or []:
        if isinstance(app, dict) and app.get("bundleIdentifier") == BUNDLE_ID:
            versions = app.get("versions")
            return versions if isinstance(versions, list) else []
    return []


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", required=True, help="built IPA file")
    parser.add_argument("--download-url", required=True, help="public URL of this IPA")
    parser.add_argument("--date", required=True, help="release date in ISO 8601 format")
    parser.add_argument("--out", default=str(DEFAULT_OUT), help="source JSON file to write")
    args = parser.parse_args()

    ipa = Path(args.ipa)
    out = Path(args.out)
    info = read_info(ipa)
    source = build_source(info, ipa, args.download_url, args.date, old_versions_from(out))
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes((json.dumps(source, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
    app = source["apps"][0]
    entry = app["versions"][0]
    print(
        f"wrote {out}: ePhone {entry['version']} build {entry['buildVersion']}, "
        f"{entry['size']:,} bytes, {len(app['versions'])} version(s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""3.0.1: release notes and the FlareStore source (AltStore format; also Feather, SideStore, ESign).

usage: release_source.py notes <notes.md>
       release_source.py source <source.json> <tag> <ipa size> <date ISO>
Version, build and the newest changelog entry come from Shared/Shared.swift.
Keeps the 15 newest versions, newest first.
"""
import json, os, re, sys
from pathlib import Path

REPO = "Diam0ndNEX/ScreenLingo"
RAW = f"https://raw.githubusercontent.com/{REPO}/source"


def app_info():
    text = (Path(__file__).resolve().parent.parent / "Shared/Shared.swift").read_text(encoding="utf-8")
    version = re.search(r'static let version = "([^"]+)"', text)[1]
    build = re.search(r"static let build = (\d+)", text)[1]
    entry = re.search(r'\(\s*"%s",\s*"([^"]*)"' % re.escape(version), text)
    return version, build, entry[1] if entry else f"ScreenLingo {version} ({build})"


def update(source, tag, size, date):
    version, build, notes = app_info()
    old = (source.get("apps") or [{}])[0].get("versions", [])
    entry = {
        "version": version,
        "buildVersion": build,
        "date": date,
        "localizedDescription": notes,
        "downloadURL": f"https://github.com/{REPO}/releases/download/{tag}/ScreenLingo.ipa",
        "size": int(size),
        "minOSVersion": "18.0",
    }
    versions = ([entry] + [v for v in old if v.get("buildVersion") != build])[:15]
    app = {
        "name": "ScreenLingo",
        "bundleIdentifier": "com.diam0ndnex.screenlingo",
        "developerName": "Diam0ndNEX",
        "subtitle": "Live screen translation",
        "localizedDescription": "Translates subtitles and other text on screen while you watch.",
        "iconURL": f"{RAW}/icon.png",
        "tintColor": "#4F6BED",
        "category": "utilities",
        # Old AltStore readers look at these top-level fields.
        "version": version,
        "versionDate": date,
        "versionDescription": notes,
        "downloadURL": entry["downloadURL"],
        "size": entry["size"],
        "versions": versions,
        "appPermissions": {"entitlements": [], "privacy": {}},
    }
    return {
        "name": "ScreenLingo",
        "identifier": "com.diam0ndnex.screenlingo.source",
        "subtitle": "Builds of ScreenLingo",
        # The raw branch file, not a releases link: FlareStore shows releases links as one app per release.
        "sourceURL": f"{RAW}/source.json",
        "iconURL": f"{RAW}/icon.png",
        "website": f"https://github.com/{REPO}",
        "tintColor": "#4F6BED",
        "apps": [app],
        "news": [],
    }


def main():
    if sys.argv[1] == "notes":
        version, build, notes = app_info()
        Path(sys.argv[2]).write_text(
            f"## ScreenLingo {version} (build {build})\n\n{notes}\n\nUnsigned IPA: install with TrollStore, "
            f"or add the FlareStore source:\n{RAW}/source.json\n", encoding="utf-8")
        return
    path, tag, size, date = sys.argv[2:6]
    # A damaged source file stops the run here; it must not silently replace the version list.
    source = json.loads(Path(path).read_text(encoding="utf-8")) if os.path.exists(path) else {}
    Path(path).write_text(json.dumps(update(source, tag, size, date), indent=2, ensure_ascii=False) + "\n",
                          encoding="utf-8")


if __name__ == "__main__":
    main()

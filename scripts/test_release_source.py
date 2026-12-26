#!/usr/bin/env python3
"""3.0.1: the FlareStore source and the release wiring."""
from pathlib import Path
from release_source import app_info, update

root = Path(__file__).resolve().parent.parent
version, build, notes = app_info()
assert notes.startswith(f"Build {build}:"), "the changelog needs an entry for this version"
first = update({}, "t1", 10, "2026-01-01T00:00:00Z")
again = update(first, "t2", 11, "2026-01-02T00:00:00Z")
assert len(again["apps"][0]["versions"]) == 1, "the same build is listed once"
assert again["apps"][0]["downloadURL"].endswith("/t2/ScreenLingo.ipa")
many = {"apps": [{"versions": [{"buildVersion": str(n)} for n in range(30)]}]}
assert len(update(many, "t", 1, "d")["apps"][0]["versions"]) == 15
project = (root / "project.yml").read_text(encoding="utf-8")
assert f'PRODUCT_BUNDLE_IDENTIFIER: {first["apps"][0]["bundleIdentifier"]}\n' in project
workflow = (root / ".github/workflows/build.yml").read_text(encoding="utf-8")
assert "scripts/publish_release.sh" in workflow
print("release source contracts passed")

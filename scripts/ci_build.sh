#!/bin/bash
# 3.0.0: icon, project, Release build, version check, ScreenLingo.ipa. Compiler errors go to the run summary.
set -euo pipefail
cd "$(dirname "$0")/.."
( python3 -m venv .venv && .venv/bin/pip install -q pillow && .venv/bin/python scripts/make_icon.py App/Assets.xcassets ) & icon=$!
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
command -v xcodegen >/dev/null || brew install xcodegen
wait $icon
xcodegen generate
log=$(mktemp)
if ! xcodebuild -project ScreenLingo.xcodeproj -scheme ScreenLingo -configuration Release -sdk iphoneos \
    -derivedDataPath build COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build >"$log" 2>&1; then
  errors=$(grep -E "error:" "$log" | sort -u | head -60 || true)
  [ -z "$errors" ] && errors=$(tail -40 "$log")
  echo "$errors"
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] && { echo "## Build failed"; echo '```'; echo "$errors"; echo '```'; } >>"$GITHUB_STEP_SUMMARY"
  exit 1
fi
grep -c "warning:" "$log" | sed 's/$/ warnings/' || true
python3 - <<'PY'
import plistlib, re
from pathlib import Path
source = Path('Shared/Shared.swift').read_text()
version = re.search(r'static let version = "([^"]+)"', source)[1]
build = re.search(r'static let build = (\d+)', source)[1]
app = Path('build/Build/Products/Release-iphoneos/ScreenLingo.app')
extensions = list((app / 'PlugIns').glob('*.appex'))
assert len(extensions) == 1, 'Expected one capture extension'
for bundle in [app, *extensions]:
    with (bundle / 'Info.plist').open('rb') as f:
        info = plistlib.load(f)
    assert info['CFBundleShortVersionString'] == version, info
    assert info['CFBundleVersion'] == build, info
    assert info['CFBundleIdentifier'].startswith('com.diam0ndnex.screenlingo'), info
print(f'Verified app and extension: {version} ({build})')
PY
rm -rf Payload ScreenLingo.ipa
mkdir Payload
cp -R build/Build/Products/Release-iphoneos/ScreenLingo.app Payload/
zip -qry ScreenLingo.ipa Payload
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && echo "ScreenLingo.ipa: $(du -h ScreenLingo.ipa | cut -f1)" >>"$GITHUB_STEP_SUMMARY" || true

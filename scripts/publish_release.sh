#!/usr/bin/env bash
# 2.7.3: makes the GitHub release for ScreenLingo.ipa and updates the FlareStore source on the `source` branch
# (a branch of its own, so updating it never starts another app build). Needs GH_TOKEN with contents: write.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' Shared/Shared.swift)"
BUILD="$(sed -n 's/.*static let build = \([0-9]*\).*/\1/p' Shared/Shared.swift)"
TAG="v$VERSION-b$BUILD"
WORK="$(mktemp -d)"

python3 scripts/release_source.py notes "$WORK/notes.md"
if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" ScreenLingo.ipa --clobber
else
  gh release create "$TAG" ScreenLingo.ipa --target "${GITHUB_SHA:-main}" \
    --title "ScreenLingo $VERSION (build $BUILD)" --notes-file "$WORK/notes.md"
fi

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
if git ls-remote --exit-code --heads origin source >/dev/null 2>&1; then
  git fetch -q --depth 1 origin source
  git worktree add -q "$WORK/src" FETCH_HEAD
else
  git worktree add -q --detach "$WORK/src"
  git -C "$WORK/src" checkout -q --orphan source
  git -C "$WORK/src" rm -rqf .
fi
python3 scripts/release_source.py source "$WORK/src/source.json" "$TAG" \
  "$(wc -c < ScreenLingo.ipa | tr -d ' ')" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
python3 scripts/make_icon.py "$WORK/icon"
cp "$WORK/icon/AppIcon.appiconset/icon-1024.png" "$WORK/src/icon.png"
git -C "$WORK/src" add -A
git -C "$WORK/src" diff --cached --quiet || git -C "$WORK/src" commit -qm "ScreenLingo $VERSION ($BUILD) in the source"
git -C "$WORK/src" push -q origin HEAD:refs/heads/source
echo "Released $TAG and updated the FlareStore source" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

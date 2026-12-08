#!/bin/zsh
# Tag, build, zip and publish a GitHub release that the in-app updater picks up. Safe to rerun after a partial failure.
#   scripts/release.sh 1.2.0
set -euo pipefail
cd "$(dirname "$0")/.."
V=${1:?usage: scripts/release.sh <version, e.g. 1.2.0>}
T=v$V
[[ -z $(git status --porcelain) ]] || { echo "working tree not clean" >&2; exit 1; }
if git rev-parse -q --verify "refs/tags/$T" >/dev/null; then
  [[ $(git rev-parse "$T^{commit}") == $(git rev-parse HEAD) ]] || { echo "$T exists on another commit" >&2; exit 1; }
else
  git tag -a "$T" -m "$T"
fi
VERSION=$V scripts/bundle.sh
for a in arm64 x86_64; do lipo build/MyMCP.app/Contents/MacOS/MyMCP -verify_arch $a; done
ZIP=build/MyMCP.zip
rm -f "$ZIP"
ditto -c -k --keepParent build/MyMCP.app "$ZIP"
git push origin HEAD "$T"
# Draft first: releases/latest ignores drafts, so the updater never sees a release without its zip.
gh release view "$T" >/dev/null 2>&1 || gh release create "$T" --draft --title "MyMCP $T" --generate-notes
gh release upload "$T" "$ZIP" --clobber
gh release edit "$T" --draft=false --latest

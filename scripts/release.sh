#!/bin/zsh
# Tag, build, zip and publish a GitHub release that the in-app updater picks up.
#   scripts/release.sh 1.2.0
set -euo pipefail
cd "$(dirname "$0")/.."
V=${1:?usage: scripts/release.sh <version, e.g. 1.2.0>}
[[ -z $(git status --porcelain) ]] || { echo "working tree not clean" >&2; exit 1; }
VERSION=$V scripts/bundle.sh
ZIP=build/MyMCP.zip
rm -f "$ZIP"
ditto -c -k --keepParent build/MyMCP.app "$ZIP"
git tag -a "v$V" -m "v$V"
git push origin HEAD "v$V"
gh release create "v$V" "$ZIP" --title "MyMCP v$V" --generate-notes

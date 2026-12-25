#!/usr/bin/env bash
# Releases a version from your Mac: `scripts/release.sh <version>`, for example 0.4.1. Rename "Unreleased" in CHANGELOG.md to
# the version first, on main. A pushed tag can never be moved, because SwiftPM remembers its revision, so the tag is made only
# after every check passed for exactly the commit it names. The GitHub release gets its text from the changelog section.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $*"; exit 1; }

version=${1:-}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "name a plain version, for example: scripts/release.sh 0.4.1"
[ -z "$(git status --porcelain)" ] || fail "commit or stash your changes first; a release has to be what was checked"
git fetch -q --tags origin main || fail "cannot reach origin"
commit=$(git rev-parse HEAD)
[ "$commit" = "$(git rev-parse origin/main)" ] || fail "HEAD is not origin/main; a release is a commit of main"
[ -z "$(git tag -l "$version")" ] || fail "$version is already tagged; never move or reuse a tag"
notes=$(awk -v h="## $version" '$0 == h { found = 1; next } /^## / { if (found) exit } found' CHANGELOG.md)
[ -n "$(tr -d '[:space:]' <<< "$notes")" ] || fail "CHANGELOG.md has no '## $version' section"
gh auth status > /dev/null 2>&1 || fail "gh is not signed in (gh auth login)"

scripts/check.sh all --if-new || fail "$version is not released"
git tag -a "$version" -m "SwilChain $version" "$commit"
git push -q origin "refs/tags/$version" || { git tag -d "$version" > /dev/null; fail "could not push the tag; nothing is released"; }
gh release create "$version" --verify-tag --title "SwilChain $version" --notes "$notes" > /dev/null \
    || fail "$version is tagged, but its GitHub release is missing; run: gh release create $version --verify-tag --notes '...'"
echo "OK: released $version (${commit:0:7})"

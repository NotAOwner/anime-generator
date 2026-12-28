#!/bin/zsh
# Publish the version in VERSION as a GitHub release: the app's update channel downloads it from there.
# Usage: scripts/release.sh [--beta]   (--beta: a pre-release, only for the Beta channel)
#
# Before: bump VERSION, add a "## <version>" section at the top of CHANGELOG.md (its text becomes the release
# notes), commit and push. The script builds, zips build/Anime-Generator.zip, tags v<version> and creates the release.
# It also attaches MLX-Gen.zip and WAI-Gen.zip, containing the same app under the previous names: copies from those
# versions look for that asset name and bundle id, so they update themselves to this version too.
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
VERSION=$(cat VERSION)
PRE=()
[[ "${1:-}" == "--beta" ]] && PRE=(--prerelease)

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "Commit your changes first"; exit 1; }
git fetch -q origin
[[ "$(git rev-parse HEAD)" == "$(git rev-parse '@{u}')" ]] || { echo "Push first (HEAD isn't origin's)"; exit 1; }
git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null && { echo "v$VERSION already exists: bump VERSION"; exit 1; }
head -20 CHANGELOG.md | grep -q "^## $VERSION" || { echo "CHANGELOG.md needs a '## $VERSION' section at the top"; exit 1; }

SIGN_ID=- scripts/make-app.sh   # releases are always ad hoc (no certificate from this Mac in them)
rm -f build/Anime-Generator.zip build/MLX-Gen.zip build/WAI-Gen.zip
ditto -c -k --keepParent "build/Anime Generator.app" build/Anime-Generator.zip
rm -rf build/compat
mkdir -p build/compat
cp -R "build/Anime Generator.app" "build/compat/MLX-Gen.app"
ditto -c -k --keepParent "build/compat/MLX-Gen.app" build/MLX-Gen.zip
cp -R "build/Anime Generator.app" "build/compat/WAI Gen.app"
ditto -c -k --keepParent "build/compat/WAI Gen.app" build/WAI-Gen.zip
rm -rf build/compat

NOTES=$(awk '/^## /{n++} n==1' CHANGELOG.md | tail -n +2)
git tag "v$VERSION"
git push -q origin "v$VERSION"
gh release create "v$VERSION" build/Anime-Generator.zip build/MLX-Gen.zip build/WAI-Gen.zip \
    --title "Anime Generator $VERSION" --notes "$NOTES" --verify-tag $PRE
echo "Released v$VERSION ($(du -h build/Anime-Generator.zip | cut -f1))"

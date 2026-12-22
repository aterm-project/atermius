#!/usr/bin/env bash
# Builds the site and publishes dist/ as a new commit on the gh-pages branch,
# which GitHub Pages serves at https://aterm-project.github.io/atermius/.
# The branch holds build output only: every publish replaces all of its files.
set -euo pipefail
cd "$(dirname "$0")"
remote="${1:-$(git remote get-url origin)}"
source_commit="$(git rev-parse --short=12 HEAD)"

npm ci --no-audit --no-fund
npm run build

publish="$(mktemp -d)"
trap 'rm -rf "$publish"' EXIT
git clone -q --depth 1 --branch gh-pages "$remote" "$publish"
git -C "$publish" rm -rq --ignore-unmatch .
cp -a dist/. "$publish/"
touch "$publish/.nojekyll"
git -C "$publish" add -A
if git -C "$publish" diff --cached --quiet; then
  echo "The published site is already up to date."
  exit 0
fi
git -C "$publish" -c user.name="$(git config user.name)" -c user.email="$(git config user.email)" \
  commit -q -m "Site build from ${source_commit}"
git -C "$publish" push "$remote" gh-pages

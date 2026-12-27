#!/usr/bin/env bash
# Builds the site and publishes dist/ as a new commit on the gh-pages branch,
# which GitHub Pages serves at https://aterm-project.github.io/atermius/.
# The branch holds build output only: every publish replaces all of its files.
set -euo pipefail
cd "$(dirname "$0")"
remote="${1:-origin}"
source_commit="$(git rev-parse --short=12 HEAD)"

npm ci --no-audit --no-fund
npm run build

npm test

# The only index used here belongs to this build. No checkout is needed.
git fetch "$remote" gh-pages
parent=$(git rev-parse FETCH_HEAD)
repository=$(git rev-parse --absolute-git-dir)
publish=$(mktemp -d)
trap 'rm -rf "$publish"' EXIT
export GIT_INDEX_FILE="$publish/index"
cd dist
export GIT_DIR="$repository" GIT_WORK_TREE="$PWD"
git read-tree --empty
find . -type f -printf '%P\0' | git update-index --add -z --stdin
tree=$(git write-tree)
if [[ "$tree" == "$(git rev-parse "$parent^{tree}")" ]]; then
  echo "The published site is already up to date."
  exit 0
fi
commit=$(git commit-tree "$tree" -p "$parent" -m "Site build from ${source_commit}")
git push "$remote" "$commit:refs/heads/gh-pages"

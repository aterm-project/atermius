#!/usr/bin/env bash
# Redraws every picture in site/src/assets/shots from the client's current
# pages (apps/client/test/site_shots). Nothing is replaced unless all succeed.
#
# FLUTTER_ROOT picks the Flutter SDK; ATERMIUS_FLUTTER_TEST replaces the whole
# `flutter test` command, which gets the test file as its argument.
set -euo pipefail

site=$(cd "$(dirname "$0")/.." && pwd)
shots=$site/src/assets/shots
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

if [ -n "${ATERMIUS_FLUTTER_TEST:-}" ]; then
  read -r -a run <<<"$ATERMIUS_FLUTTER_TEST"
else
  if [ -n "${FLUTTER_ROOT:-}" ]; then
    flutter=$FLUTTER_ROOT/bin/flutter
  else
    flutter=$(command -v flutter || echo "$HOME/.cache/atermius/flutter/bin/flutter")
  fi
  run=("$flutter" test --no-pub --concurrency=1)
fi

(cd "$site/../apps/client" &&
  ATERMIUS_SITE_SHOTS_DIR=$out "${run[@]}" test/site_shots/site_shots_test.dart)

# Every picture the site has must have been drawn again.
for picture in "$shots"/*.png; do
  [ -s "$out/${picture##*/}" ] ||
    { echo "no new ${picture##*/}; pictures left as they were" >&2; exit 1; }
done

# Smaller files, the same pixels (sharp comes with the site's dependencies).
if (cd "$site" && node -e "require('sharp')") 2>/dev/null; then
  (cd "$site" && node - "$out" <<'JS'
const fs = require('fs');
const sharp = require('sharp');
const dir = process.argv[2];
(async () => {
  for (const name of fs.readdirSync(dir)) {
    const file = `${dir}/${name}`;
    const smaller = await sharp(file)
      .png({ compressionLevel: 9, adaptiveFiltering: true })
      .toBuffer();
    if (smaller.length < fs.statSync(file).size) fs.writeFileSync(file, smaller);
  }
})();
JS
  )
fi

cp "$out"/*.png "$shots"/
echo "$(ls "$out" | wc -l) pictures written to ${shots#"$site/../"}"

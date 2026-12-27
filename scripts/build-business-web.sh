#!/usr/bin/env bash
# Build the hosted Flutter workspace and the standalone React portals together.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/apps/business"
npm ci --no-audit --no-fund
npm test
npm run build
cd "$root/site"
npm ci --no-audit --no-fund
npm run build
npm test
cd "$root/apps/client"
flutter pub get --enforce-lockfile
flutter build web --release --no-pub --no-web-resources-cdn --no-wasm-dry-run --build-name="$(cat "$root/VERSION")"
# Business assets are content-addressed by Vite and excluded from Flutter's
# offline cache. The two SPAs must not serve each other's navigation routes.
dart run tool/web_cache_manifest.dart build/web
mkdir -p build/web/business
cp -R "$root"/apps/business/dist/. build/web/business/
test -s build/web/business/index.html
cp -R "$root"/site/cloud-dist/. build/web/
test -s build/web/cloud/index.html
# The CLI and its checksums are ordinary public downloads. Cloud access is
# checked by the server during authorization, not by the installer.
bash "$root/tools/atermius-mcp-linux/package.sh" "$root/apps/client/build/web/business/linux"
printf 'Set ATERMIUS_BUSINESS_WEB_DIR=%s\n' "$PWD/build/web"

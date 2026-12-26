#!/usr/bin/env bash
# ==============================================================================
# Xcode Cloud post-clone hook for Atermius iOS / iPadOS (Runner.xcworkspace)
#
# Automatically executed by Xcode Cloud after cloning the monorepo:
#   1. Ensures CMake & Ninja are present
#   2. Installs the pinned & SHA-256 verified Flutter 3.47.5 SDK
#   3. Compiles & verifies FreeRDP 3.33.0 + OpenSSL 3.5.9 (atermius_rdp.xcframework)
#   4. Resolves locked Dart packages, generates Flutter Release xcconfig with
#      auto-incremented CI_BUILD_NUMBER, and runs CocoaPods (pod install)
# ==============================================================================
set -euo pipefail

export HOMEBREW_NO_AUTO_UPDATE=1
export FLUTTER_SUPPRESS_ANALYTICS=true
export CI=true
export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$SCRIPT_DIR/../../../.." && pwd)}"
CLIENT_DIR="$REPO_ROOT/apps/client"
IOS_DIR="$CLIENT_DIR/ios"
TOOLING_ROOT="${CI_WORKSPACE:-$(cd "$REPO_ROOT/.." && pwd)}/.tooling"

echo "==> [Xcode Cloud iOS 1/4] Checking CMake & Ninja..."
for pkg in cmake ninja; do
  if ! command -v "$pkg" >/dev/null 2>&1; then
    brew install "$pkg"
  fi
done

echo "==> [Xcode Cloud iOS 2/4] Installing verified Flutter SDK..."
python3 -I "$REPO_ROOT/.github/daily-build/recipe/flutter_sdk.py" install --dest "$TOOLING_ROOT/flutter-sdk"
export PATH="$TOOLING_ROOT/flutter-sdk/flutter/bin:$PATH"
flutter --version

echo "==> [Xcode Cloud iOS 3/4] Building & verifying FreeRDP iOS XCFramework..."
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
bash "$CLIENT_DIR/native/desktop/apple/build_engine.sh" --platform ios --jobs "$JOBS"
python3 "$CLIENT_DIR/native/desktop/apple/verify_engine.py" --platform ios

echo "==> [Xcode Cloud iOS 4/4] Generating Flutter iOS config & installing CocoaPods..."
RAW_VER="$(sed -nE 's/^version:[[:space:]]*([^[:space:]#]+).*/\1/p' "$CLIENT_DIR/pubspec.yaml" | head -n 1)"
VERSION_NAME="${RAW_VER%%+*}"
DEFAULT_BUILD="${RAW_VER#*+}"
[[ "$VERSION_NAME" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Invalid product version in pubspec.yaml" >&2; exit 1; }
[[ "$DEFAULT_BUILD" =~ ^[1-9][0-9]*$ ]] || DEFAULT_BUILD="1"
BUILD_NUM="${CI_BUILD_NUMBER:-$DEFAULT_BUILD}"

cd "$CLIENT_DIR"
flutter pub get --enforce-lockfile
flutter build ios --release --no-pub --config-only \
  --build-name="$VERSION_NAME" \
  --build-number="$BUILD_NUM" \
  --dart-define=ATERMIUS_APPSTORE=true

cd "$IOS_DIR"
pod install

echo "==> [Xcode Cloud iOS] Post-clone setup complete ($VERSION_NAME Build $BUILD_NUM)."

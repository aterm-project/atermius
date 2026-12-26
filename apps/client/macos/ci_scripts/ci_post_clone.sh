#!/usr/bin/env bash
# ==============================================================================
# Xcode Cloud post-clone hook for Atermius macOS (Runner.xcworkspace)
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
MACOS_DIR="$CLIENT_DIR/macos"
TOOLING_ROOT="${CI_WORKSPACE:-$(cd "$REPO_ROOT/.." && pwd)}/.tooling"

echo "==> [Xcode Cloud macOS 1/4] Checking CMake & Ninja..."
for pkg in cmake ninja; do
  if ! command -v "$pkg" >/dev/null 2>&1; then
    brew install "$pkg"
  fi
done

echo "==> [Xcode Cloud macOS 2/4] Installing verified Flutter SDK..."
python3 -I "$REPO_ROOT/.github/daily-build/recipe/flutter_sdk.py" install --dest "$TOOLING_ROOT/flutter-sdk"
export PATH="$TOOLING_ROOT/flutter-sdk/flutter/bin:$PATH"

echo "==> [Xcode Cloud macOS 3/4] Building & verifying FreeRDP macOS engine..."
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
bash "$CLIENT_DIR/native/desktop/apple/build_engine.sh" --platform macos --arch universal --jobs "$JOBS"
python3 "$CLIENT_DIR/native/desktop/apple/verify_engine.py" --platform macos

echo "==> [Xcode Cloud macOS 4/4] Generating Flutter macOS config & installing CocoaPods..."
RAW_VER="$(sed -nE 's/^version:[[:space:]]*([^[:space:]#]+).*/\1/p' "$CLIENT_DIR/pubspec.yaml" | head -n 1)"
VERSION_NAME="${RAW_VER%%+*}"
DEFAULT_BUILD="${RAW_VER#*+}"
[[ "$VERSION_NAME" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Invalid product version in pubspec.yaml" >&2; exit 1; }
[[ "$DEFAULT_BUILD" =~ ^[1-9][0-9]*$ ]] || DEFAULT_BUILD="1"
BUILD_NUM="${CI_BUILD_NUMBER:-$DEFAULT_BUILD}"

cd "$CLIENT_DIR"
flutter pub get --enforce-lockfile
flutter build macos --release --no-pub --config-only \
  --build-name="$VERSION_NAME" \
  --build-number="$BUILD_NUM" \
  --dart-define=ATERMIUS_APPSTORE=true

cd "$MACOS_DIR"
pod install

echo "==> [Xcode Cloud macOS] Post-clone setup complete ($VERSION_NAME Build $BUILD_NUM)."

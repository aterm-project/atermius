#!/usr/bin/env bash
# Rebuild the session helper with OpenJDK 21 and the Android 36 SDK.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")"
root=$PWD
sdk=${ANDROID_HOME:?Set ANDROID_HOME}
platform=$sdk/platforms/android-36
tools=$sdk/build-tools/36.0.0
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
if [[ -n ${SCRCPY_ARCHIVE:-} ]]; then
    cp "$SCRCPY_ARCHIVE" "$work/source.tar.gz"
else
    curl -fLsS --retry 2 https://codeload.github.com/Genymobile/scrcpy/tar.gz/refs/tags/v5.2 -o "$work/source.tar.gz"
fi
cd "$work"
echo 'c920f5d70b2eec242cf8f227e68ad01a8e75e2e7328ee579940d937986f2ff34  source.tar.gz' | sha256sum -c -
tar -xzf source.tar.gz
mkdir -p classes gen/com/genymobile/scrcpy dex
src=$work/scrcpy-5.2/server/src/main
# Android 17's version constant is the only compile-time reference to SDK 37.
sed -i 's/Build.VERSION_CODES.CINNAMON_BUN/37/' "$src/java/com/genymobile/scrcpy/AndroidVersions.java"
cat > gen/com/genymobile/scrcpy/BuildConfig.java <<'JAVA'
package com.genymobile.scrcpy;
public final class BuildConfig {
    public static final boolean DEBUG = false;
    public static final String VERSION_NAME = "5.2";
}
JAVA
(
    cd "$src/aidl"
    "$tools/aidl" -o"$work/gen" -I. android/content/IOnPrimaryClipChangedListener.aidl
    "$tools/aidl" -o"$work/gen" -I. -p "$platform/framework.aidl" android/view/IDisplayWindowListener.aidl
)
find "$src/java" gen "$root/src" -name '*.java' | sort > files
javac -encoding UTF-8 -bootclasspath "$platform/android.jar" -cp "$tools/core-lambda-stubs.jar" \
    -g:none -source 8 -target 8 -Xlint:-options -d classes @files
jar --create --file classes.jar -C classes .
cat > keep.pro <<'RULES'
-keep public class io.atermius.mirror.Mirror { public static void main(java.lang.String[]); }
-keep class android.view.IDisplayWindowListener** { *; }
-dontobfuscate
-dontoptimize
RULES
java -Xmx600m -cp "$tools/lib/d8.jar" com.android.tools.r8.R8 --release --min-api 26 --thread-count 2 \
    --lib "$platform/android.jar" --output dex --pg-conf keep.pro classes.jar
python3 - <<'PY'
from pathlib import Path
import zipfile
with zipfile.ZipFile("mirror.jar", "w") as z:
    for name, path in (("classes.dex", "dex/classes.dex"), ("META-INF/LICENSE", "scrcpy-5.2/LICENSE")):
        entry = zipfile.ZipInfo(name)
        entry.external_attr = 0o100644 << 16
        z.writestr(entry, Path(path).read_bytes(), zipfile.ZIP_DEFLATED, compresslevel=9)
PY
for path in "$root/../../apps/client/assets/adb" "$root/../atermius-mcp-linux/headless/adb"; do
    install -Dm644 mirror.jar "$path/mirror.jar"
done
sha256sum mirror.jar

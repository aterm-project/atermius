#!/usr/bin/env bash
# Build the same pinned FreeRDP engine as the clients for this Linux CPU.
set -euo pipefail
cd "$(dirname "$0")"
dest=$(realpath -m "${1:-dist/engines}")/$(go env GOHOSTARCH)
build=$(realpath -m "${2:-dist/rdp-build}")
mkdir -p "$dest" "$build"
options=()
if [[ -n "${FREERDP_ARCHIVE:-}" ]]; then
    file=$(realpath "$FREERDP_ARCHIVE")
    echo "80cbcf17a7de00909f2be805c7d93764596cd712046addc18c30594137c0b879  $file" | sha256sum -c -
    src="$build/freerdp-3.33.0"
    tar xzf "$file" -C "$build"
    options+=("-DFETCHCONTENT_SOURCE_DIR_FREERDP=$src")
else
    src="$build/_deps/freerdp-src"
fi
cmake -G Ninja -S ../../apps/client/native/desktop -B "$build" -DCMAKE_BUILD_TYPE=Release \
    -DWITH_JSON_DISABLED=ON "${options[@]}"
cmake --build "$build" --target atermius_rdp --parallel "${JOBS:-4}"
install -m 0755 "$build/libatermius_rdp.so" "$dest/libatermius_rdp.so"
install -m 0644 "$src/LICENSE" "$dest/FreeRDP-LICENSE"
printf '%s\n' 'FreeRDP 3.33.0 built with the Atermius patches in apps/client/native/desktop/freerdp_patches.cmake' > "$dest/FreeRDP-CHANGES"
ATERMIUS_RDP_LIBRARY="$dest/libatermius_rdp.so" go test -count=1 ./headless -run TestNativeEngineCreation

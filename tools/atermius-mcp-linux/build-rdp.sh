#!/usr/bin/env bash
# Build the same pinned FreeRDP engine as the clients, without a display.
set -euo pipefail
cd "$(dirname "$0")"
native=$(go env GOHOSTARCH)
arch=${RDP_TARGET_ARCH:-$native}
case "$arch" in
    amd64) machine='Advanced Micro Devices X86-64' ;;
    arm64) machine='AArch64' ;;
    *) echo 'Expected amd64 or arm64' >&2; exit 1 ;;
esac
if [[ $arch != "$native" && -z ${CMAKE_TOOLCHAIN_FILE:-} ]]; then
    echo 'Cross-building requires CMAKE_TOOLCHAIN_FILE' >&2
    exit 1
fi
dest=$(realpath -m "${1:-dist/engines}")/$arch
build=$(realpath -m "${2:-dist/rdp-build/$arch}")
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
# A launcher keeps local paths out of both __FILE__ and FreeRDP's buildflags.
launcher="$build/compile.sh"
cat > "$launcher" <<'SH'
#!/usr/bin/env bash
set -eu
compiler=$1
shift
exec "$compiler" "-ffile-prefix-map=$RDP_SOURCE_ROOT=." "-ffile-prefix-map=$RDP_BUILD_ROOT=build" "$@"
SH
chmod 755 "$launcher"
export RDP_SOURCE_ROOT="$(realpath ../..)" RDP_BUILD_ROOT="$build"
cmake -G Ninja -S ../../apps/client/native/desktop -B "$build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER_LAUNCHER="$launcher" -DCMAKE_CXX_COMPILER_LAUNCHER="$launcher" \
    -DCMAKE_SKIP_RPATH=ON -DWITH_UNICODE_BUILTIN=ON -DWITH_JSON_DISABLED=ON "${options[@]}"
cmake --build "$build" --target atermius_rdp --parallel "${JOBS:-4}"
header=$(LC_ALL=C readelf -h "$build/libatermius_rdp.so")
[[ "$header" == *"$machine"* ]] || { echo "Unexpected engine architecture for $arch" >&2; exit 1; }
if [[ $arch == "$native" ]]; then
    ATERMIUS_RDP_LIBRARY="$build/libatermius_rdp.so" go test -count=1 ./headless -run TestNativeEngineCreation
fi
install -m 0755 "$build/libatermius_rdp.so" "$dest/libatermius_rdp.so"
install -m 0644 "$src/LICENSE" "$dest/FreeRDP-LICENSE"
printf '%s\n' 'FreeRDP 3.33.0 built with the Atermius patches in apps/client/native/desktop/freerdp_patches.cmake' > "$dest/FreeRDP-CHANGES"

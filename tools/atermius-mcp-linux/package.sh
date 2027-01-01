#!/usr/bin/env bash
# Build a self-contained executable with its documentation and dependency notices.
set -euo pipefail
cd "$(dirname "$0")"
out=$(realpath -m "${1:-dist}")
mkdir -p "$out"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
name=atermius-mcp-linux
version=$(go run . version)
if [[ -n ${ATERMIUS_RELEASE_TAG:-} ]]; then
    version=$(python3 -I ../../scripts/release_version.py --tag "$ATERMIUS_RELEASE_TAG")
fi
[[ "$version" =~ ^[0-9]{8}[.][1-9][0-9]{0,3}$ ]] || { echo "Invalid date version" >&2; exit 1; }
bundle="$stage/$name"
mkdir -p "$bundle/licenses"
cp README.md atermius-remote-access.service "$bundle/"
cp ../../apps/client/assets/adb/NOTICE "$bundle/licenses/scrcpy-NOTICE"
mkdir -p "$bundle/skydive"
cp ../skydive/{README.md,planner.py,setup.py,test_planner.py,windows-controls.ps1,atermius-skydive.service} "$bundle/skydive/"
cp "$(go env GOROOT)/LICENSE" "$bundle/licenses/Go-LICENSE"
while IFS=$'\t' read -r module directory; do
    label=${module//\//_}
    for notice in "$directory"/LICENSE* "$directory"/NOTICE* "$directory"/COPYING*; do
        if [[ -f "$notice" ]]; then
            cp "$notice" "$bundle/licenses/$label-${notice##*/}"
        fi
    done
done < <(go list -mod=readonly -deps -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Dir}}{{end}}{{end}}' . | sort -u)
for arch in amd64 arm64; do
    rm -f "$bundle/libatermius_rdp.so" "$bundle/licenses"/FreeRDP-*
    engine="${MCP_RDP_ENGINE_DIR:-dist/engines}/$arch"
    if [[ -f "$engine/libatermius_rdp.so" ]]; then
        cp "$engine/libatermius_rdp.so" "$bundle/"
        cp "$engine/FreeRDP-LICENSE" "$engine/FreeRDP-CHANGES" "$bundle/licenses/"
    fi
    GOOS=linux GOARCH="$arch" CGO_ENABLED=0 go build -mod=readonly -buildvcs=false -trimpath -ldflags="-s -w -X main.version=$version" -o "$bundle/$name" .
    archive="$name-$version-$arch.tar.gz"
    tar -C "$stage" -czf "$out/$archive" "$name"
    (cd "$out" && sha256sum "$archive") > "$out/$archive.sha256"
done

#!/usr/bin/env bash
# Builds plugin.autoconfig against the jars of an installed TAKX.
set -euo pipefail
TAKX_DIR=${1:-/opt/TAKX-CIV}
if [ -z "${1:-}" ] && [ ! -d "$TAKX_DIR" ]; then TAKX_DIR=/opt/TAKX; fi
here=$(cd "$(dirname "$0")" && pwd)
out=$here/build
[ -d "$TAKX_DIR/load" ] || { echo "not a TAKX install: $TAKX_DIR" >&2; exit 1; }
rm -rf "$out"
mkdir -p "$out/classes"
cp=$(find "$TAKX_DIR/load" "$TAKX_DIR/modules" -name '*.jar' | paste -sd:)
mapfile -t sources < <(find "$here/src" -name '*.java')
javac --release 17 -proc:none -d "$out/classes" -cp "$cp" "${sources[@]}"
printf 'Implementation-Version: 0.4.0\nPlatform-Version: 5.8.0\n' > "$out/manifest.txt"
jar --create --file "$out/plugin.autoconfig-0.4.0.jar" --manifest "$out/manifest.txt" -C "$out/classes" .
echo "$out/plugin.autoconfig-0.4.0.jar"

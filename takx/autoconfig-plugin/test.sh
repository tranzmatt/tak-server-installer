#!/usr/bin/env bash
# Tests of the parts that need no TAKX jars. Needs only a JDK, not TAKX.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$here/src/local/takx/autoconfig
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
javac --release 17 -d "$out" "$src/Gpsd.java" "$src/GpsdClient.java" "$src/ServerPackage.java" \
    "$here/test/local/takx/autoconfig/GpsdTest.java" "$here/test/local/takx/autoconfig/ServerPackageTest.java"
timeout 60 java -cp "$out" local.takx.autoconfig.GpsdTest
timeout 60 java -cp "$out" local.takx.autoconfig.ServerPackageTest

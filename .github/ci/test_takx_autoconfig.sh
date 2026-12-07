#!/usr/bin/env bash
# The TAKX auto-configure plugin's parts that need no TAKX install, and its launcher. Needs a JDK 17+.
#   bash .github/ci/test_takx_autoconfig.sh
set -euo pipefail
# GitHub's runners name their JDK 17 here; use it rather than whatever the default happens to be.
if [ -n "${JAVA_HOME_17_X64:-}" ]; then PATH=$JAVA_HOME_17_X64/bin:$PATH; fi
cd "$(git rev-parse --show-toplevel)/takx/autoconfig-plugin"
./test.sh
./test_launch.sh

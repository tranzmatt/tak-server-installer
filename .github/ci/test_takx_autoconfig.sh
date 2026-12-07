#!/usr/bin/env bash
# The TAKX auto-configure plugin's parts that need no TAKX install, and its launcher. Needs a JDK 17+.
#   bash .github/ci/test_takx_autoconfig.sh
set -euo pipefail
cd "$(git rev-parse --show-toplevel)/takx/autoconfig-plugin"
./test.sh
./test_launch.sh

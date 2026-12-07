#!/usr/bin/env bash
# The TAKX auto-configure plugin's parts that need no TAKX install, its launcher and package maker. Needs a JDK 17+.
#   bash .github/ci/test_takx_autoconfig.sh
set -euo pipefail
# GitHub's runners name their JDK 17 here; use it rather than whatever the default happens to be.
if [ -n "${JAVA_HOME_17_X64:-}" ]; then PATH=$JAVA_HOME_17_X64/bin:$PATH; fi
cd "$(git rev-parse --show-toplevel)"
# Keys, certificates and enrollment packages come from your TAK server and never belong in the repo.
for f in takx/configs/anything takx/x.p12 takx/x.pfx takx/x.jks takx/x.pem takx/x.key takx/autoconfig-plugin/x.zip; do
  git check-ignore -q --no-index "$f" || { echo "FAIL git would not ignore $f"; exit 1; }
done
if git ls-files takx | grep -iE '\.(p12|pfx|jks|pem|key|zip)$|^takx/configs/'; then
  echo "FAIL the files above must not be in the repo"; exit 1
fi
cd takx/autoconfig-plugin
./test.sh
./test_launch.sh
./test_package.sh

#!/usr/bin/env bash
# takx/install-takx.sh against a stand-in installer. Like the real TAKX one, it ignores the folder it is
# given: it uses the folder the product is registered in, else <opt>/<product name>.
#   bash .github/ci/test_install_takx.sh
set -uo pipefail
script=$(git rev-parse --show-toplevel)/takx/install-takx.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export TAKX_OPT=$tmp/opt TAKX_DATA_BASE=$tmp/local TAKX_REGISTRY=$tmp/prefs.xml RAN=$tmp/ran
mkdir -p "$TAKX_OPT" "$TAKX_DATA_BASE" "$tmp/meta" "$tmp/jdk/bin" "$tmp/bin"
printf '#!/bin/sh\necho %s >&2\n' "'openjdk version \"17.0.1\"'" > "$tmp/jdk/bin/java"
printf '#!/bin/sh\n' > "$tmp/jdk/bin/javac"
printf '#!/bin/sh\necho aarch64\n' > "$tmp/bin/uname"
chmod +x "$tmp/jdk/bin/java" "$tmp/jdk/bin/javac" "$tmp/bin/uname"

# installer FILE ID NAME
installer() {
  printf '<config>\n    <variable name="buildFlavor" value="x" />\n    <variable name="applicationId" value="%s" />\n    <variable name="applicationShortName" value="%s" />\n    <variable name="applicationFullName" value="%s" />\n    <variable name="releaseVersion" value="5.8.0" />\n</config>\n' \
    "$2" "$2" "$3" > "$tmp/meta/i4jparams.conf"
  tar czf "$tmp/meta/payload.tgz" -C "$tmp/meta" i4jparams.conf
  {
    printf '#!/bin/sh\n# INSTALL4J\n# tail -c %s\n' "$(stat -c %s "$tmp/meta/payload.tgz")"
    printf 'id=%s name=%s\n' "$2" "$3"
    cat <<'FAKE'
echo "$id $*" >> "$RAN"
dir=$(sed -n "s/.*key=\"instdir$id\" value=\"\([^\"]*\)\".*/\1/p" "$TAKX_REGISTRY" 2>/dev/null)
dir=${dir:-$TAKX_OPT/$name}
mkdir -p "$dir/.install4j" "$dir/jre/bin"
# the first 20 bytes of an x86-64 program
printf '\177ELF\2\1\1\0\0\0\0\0\0\0\0\0\2\0\076\0' > "$dir/jre/bin/java"
echo "<entry key=\"instdir$id\" value=\"$dir\"/>" >> "$TAKX_REGISTRY"
exit 0
FAKE
    cat "$tmp/meta/payload.tgz"
  } > "$1"
}
installer "$tmp/civ.sh" takx TAKX
installer "$tmp/gov.sh" takx-gov TAKX-GOV

failures=0
check() {
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$tmp/out" | tail -6; fi
}
plain() { PATH=$tmp/bin:$PATH bash "$script" --no-sudo --java-home "$tmp/jdk" "$@" > "$tmp/out" 2>&1; }
# The stand-in uname says aarch64, so most cases need the override.
run() { plain --allow-arm64 "$@"; }
said() { grep -qF -- "$1" "$tmp/out"; }
reset() { rm -rf "${TAKX_OPT:?}"/* "$TAKX_REGISTRY" "$RAN"; }
stops() { rm -f "$RAN"; ! run "$@" && [ ! -e "$RAN" ]; }

reset
check "fresh install succeeds" run --installer "$tmp/civ.sh"
check "says the folder the installer uses" said "install   : $TAKX_OPT/TAKX"
check "says the data folder the installer uses" said "data dir  : $TAKX_DATA_BASE/TAKX"
check "reports where it really went" said "Installed to $TAKX_OPT/TAKX"
check "swaps the x64 Java there" test -L "$TAKX_OPT/TAKX/jre" -a -e "$TAKX_OPT/TAKX/jre.x64"

check "an existing install stops it" stops --installer "$tmp/civ.sh"
check "and says where it is" said "already installed in $TAKX_OPT/TAKX"
before=$(sha256sum "$tmp/jdk/bin/java")
check "--upgrade goes ahead" run --installer "$tmp/civ.sh" --upgrade
check "an upgrade writes nothing into the system Java" test "$(sha256sum "$tmp/jdk/bin/java")" = "$before"
check "and the Java is swapped again" test -L "$TAKX_OPT/TAKX/jre" -a -d "$TAKX_OPT/TAKX/jre.x64" -a ! -L "$TAKX_OPT/TAKX/jre.x64"
installer "$tmp/civ.sh" takx TAKX   # leaves the CIV metadata in $tmp/meta for the next file
printf '#!/bin/sh\n# INSTALL4J\n# tail -c %s\nexit 3\n' "$(stat -c %s "$tmp/meta/payload.tgz")" > "$tmp/fails.sh"
cat "$tmp/meta/payload.tgz" >> "$tmp/fails.sh"
check "a failed upgrade fails" bash -c '! "$@" > /dev/null 2>&1' _ env PATH="$tmp/bin:$PATH" bash "$script" --allow-arm64 --no-sudo --java-home "$tmp/jdk" --installer "$tmp/fails.sh" --upgrade
check "and leaves TAKX pointed at the system Java" test -L "$TAKX_OPT/TAKX/jre"
check "another product is not stopped by it" run --installer "$tmp/gov.sh"
check "and gets its own folder" said "Installed to $TAKX_OPT/TAKX-GOV"

reset
mkdir -p "$TAKX_OPT/TAKX-CIV/.install4j"
echo "<entry key=\"instdirtakx\" value=\"$TAKX_OPT/TAKX-CIV\"/>" > "$TAKX_REGISTRY"
check "a registered folder stops it" stops --installer "$tmp/civ.sh"
check "and is the one named" said "already installed in $TAKX_OPT/TAKX-CIV"
check "--upgrade follows the registered folder" run --installer "$tmp/civ.sh" --upgrade
check "swaps Java in the registered folder" test -L "$TAKX_OPT/TAKX-CIV/jre"

reset
echo "<entry key=\"instdirtakx\" value=\"$tmp/gone\"/>" > "$TAKX_REGISTRY"
check "a record of a removed install does not stop it" run --installer "$tmp/civ.sh" --dry-run

reset
check "--dir elsewhere stops it" stops --installer "$tmp/civ.sh" --dir "$tmp/opt/mine"
check "and says why" said "chooses its own folder"
check "and how to choose one" said "--console"
check "--data-dir elsewhere stops it" stops --installer "$tmp/civ.sh" --data-dir "$tmp/mine-data"
check "--prefix elsewhere stops it" stops --installer "$tmp/civ.sh" --prefix "$tmp/srv"
check "--dir that matches is accepted" run --installer "$tmp/civ.sh" --dir "$TAKX_OPT/TAKX"

reset
check "dry run installs nothing" run --installer "$tmp/civ.sh" --dry-run
check "dry run did not run the installer" test ! -e "$RAN"

reset
rm -f "$RAN"
check "arm64 stops by default" bash -c '! "$@"' _ env PATH="$tmp/bin:$PATH" bash -c 'bash "$1" --no-sudo --java-home "$2" --installer "$3" > "$4" 2>&1' _ "$script" "$tmp/jdk" "$tmp/civ.sh" "$tmp/out"
check "and runs no installer" test ! -e "$RAN"
check "and says TAKX will not start" said "will not start"
check "and names the override" said "--allow-arm64"
check "arm64 dry run stops too" bash -c '! PATH="$1:$PATH" bash "$2" --dry-run --installer "$3" > /dev/null 2>&1' _ "$tmp/bin" "$script" "$tmp/civ.sh"
printf '#!/bin/sh\necho x86_64\n' > "$tmp/bin/uname"
check "x86-64 needs no override" plain --installer "$tmp/civ.sh" --dry-run

if [ "$failures" -gt 0 ]; then echo "$failures FAILED"; exit 1; fi
echo "all tests passed"

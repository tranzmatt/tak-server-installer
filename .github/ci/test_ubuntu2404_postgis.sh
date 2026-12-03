#!/usr/bin/env bash
# Checks that the Ubuntu 24.04 install script gets PostGIS onto a machine before the TAK package.
# Field: with Ubuntu Pro (ESM), apt prefers ESM's gdal-data 3.8.4 over the newer one the PostgreSQL repository's
# PostGIS needs, so TAK's dependencies could not be met and "apt --fix-broken install -y" removed takserver.
# This runs the script's own install_postgis function against fake apt-get, apt-cache and dpkg-deb.
# No root, no network:
#   bash .github/ci/test_ubuntu2404_postgis.sh
set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 2
INSTALL=ubuntu-24.04/Ubuntu_24.04_TAK_Server_install.sh
fails=0

ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; shift; [ "$#" -gt 0 ] && printf '     %s\n' "$@"; fails=$((fails + 1)); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sed -n '/^# >>> postgis/,/^# <<< postgis/p' "$INSTALL" > "$work/block.sh"
if [ ! -s "$work/block.sh" ]; then
  fail "install script: no block between '# >>> postgis' and '# <<< postgis'"
  echo "$fails PostGIS check(s) failed"; exit 1
fi
# shellcheck disable=SC1091
. "$work/block.sh"
if declare -F install_postgis >/dev/null; then ok "install script: block defines install_postgis"; \
else fail "install script: block does not define install_postgis"; echo "$fails PostGIS check(s) failed"; exit 1; fi

# --- the script calls it before the TAK package goes in, and stops if it fails
call_at=$(grep -n -m1 -E '^if ! install_postgis "\$DEBFILE"' "$INSTALL" | cut -d: -f1)
dpkg_at=$(grep -n -m1 -E '^dpkg -i "\$DEBFILE"' "$INSTALL" | cut -d: -f1)
if [ -n "$call_at" ] && [ -n "$dpkg_at" ] && [ "$call_at" -lt "$dpkg_at" ]; then ok "install script: PostGIS is installed before dpkg -i"; \
else fail "install script: install_postgis is not called before dpkg -i (call ${call_at:-none}, dpkg -i ${dpkg_at:-none})"; fi
after_call=$(awk -v s="${call_at:-1}" 'NR >= s && NR < s + 4' "$INSTALL")
if grep -q '^    exit 1' <<<"$after_call"; then ok "install script: stops with exit 1 when PostGIS cannot be installed"; \
else fail "install script: no exit 1 right after a failed install_postgis"; fi

# --- the dependency fix-up may never remove packages (that is how takserver disappeared)
unsafe=$(grep -nE '^[^#]*--fix-broken' "$INSTALL" | grep -v -- '--no-remove' || true)
if [ -z "$unsafe" ]; then ok "install script: apt --fix-broken may not remove packages"; \
else fail "install script: apt --fix-broken without --no-remove" "$unsafe"; fi

# --- fakes
mkdir -p "$work/bin"
cat > "$work/bin/dpkg-deb" <<'EOF'
#!/usr/bin/env bash
echo "$FAKE_DEPENDS"
EOF
cat > "$work/bin/apt-cache" <<'EOF'
#!/usr/bin/env bash
# Fake "apt-cache madison PKG", newest first like the real one.
[ "$1" = madison ] || exit 1
esm="https://esm.ubuntu.com/apps/ubuntu noble-apps-security/main amd64 Packages"
pgdg="https://apt.postgresql.org/pub/repos/apt noble-pgdg/main amd64 Packages"
if [ "$FAKE_PGDG_GDAL" = yes ]; then
  # gdal-data has a newer build that gdal-plugins does not have yet: it must not be picked.
  [ "$2" = gdal-data ] && echo " $2 | 3.14.0+dfsg-1.pgdg24.04+1 | $pgdg"
  echo " $2 | 3.13.3+dfsg-2.pgdg24.04+1 | $pgdg"
  echo " $2 | 3.13.2+dfsg-1.pgdg24.04+1 | $pgdg"
fi
echo " $2 | 3.8.4+dfsg-3ubuntu3+esm2 | $esm"
EOF
cat > "$work/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
# Fake apt-get. A simulation (-s) acts as FAKE_PLAIN (no gdal named) or FAKE_PINNED (gdal named) says:
# clean, removes or broken. A real install is written to $FAKE_DIR/installed.
sim=no; pinned=no
for a in "$@"; do case "$a" in -s) sim=yes ;; gdal-data=*) pinned=yes ;; esac; done
if [ "$sim" = no ]; then echo "$*" >> "$FAKE_DIR/installed"; exit "${FAKE_INSTALL_RC:-0}"; fi
if [ "$pinned" = yes ]; then mode="$FAKE_PINNED"; else mode="$FAKE_PLAIN"; fi
case "$mode" in
  clean)   echo 'Inst postgresql-18-postgis-3 (3.7.0 PostgreSQL [amd64])' ;;
  removes) echo 'Remv ros-jazzy-desktop [0.11.0]'; echo 'Remv libpcl-dev [1.14.0]'; echo 'Inst postgresql-18-postgis-3 (3.7.0)' ;;
  broken)  echo 'The following packages have unmet dependencies:'
           echo ' libgdal39 : Depends: gdal-data (>= 3.13.3) but 3.8.4+esm2 is to be installed'
           echo 'E: Unable to correct problems, you have held broken packages.'; exit 100 ;;
esac
EOF
chmod +x "$work/bin/"*

DEPS18='openjdk-17-jdk, postgresql-18, postgresql-18-postgis-3, openssl, bc'
V=3.13.3+dfsg-2.pgdg24.04+1

run_case() {  # run_case PLAIN PINNED [PGDG_GDAL] [DEPENDS] [INSTALL_RC] -> sets rc, installed
  rm -f "$work/installed"
  export FAKE_DIR="$work" FAKE_PLAIN="$1" FAKE_PINNED="$2" FAKE_PGDG_GDAL="${3:-yes}" \
         FAKE_DEPENDS="${4-$DEPS18}" FAKE_INSTALL_RC="${5:-0}"
  PATH="$work/bin:$PATH" install_postgis /tmp/takserver.deb >"$work/out.txt" 2>&1; rc=$?
  installed=$(cat "$work/installed" 2>/dev/null || true)
}
out() { cat "$work/out.txt"; }

run_case clean broken
if [ "$rc" -eq 0 ] && grep -q 'postgresql-18-postgis-3' <<<"$installed" && ! grep -q 'gdal' <<<"$installed" \
   && grep -q -- '--no-remove' <<<"$installed"; then ok "without ESM: PostGIS installs plainly, GDAL not named, nothing removable"; \
else fail "without ESM: plain install (rc $rc)" "$installed" "$(out)"; fi

run_case broken clean
if [ "$rc" -eq 0 ] && grep -qF "gdal-data=$V" <<<"$installed" && grep -qF "gdal-plugins=$V" <<<"$installed" \
   && grep -q 'postgresql-18-postgis-3' <<<"$installed" && grep -q -- '--no-remove' <<<"$installed"; then
  ok "with ESM: names the newest PGDG GDAL that both packages have"; \
else fail "with ESM: pinned install (rc $rc)" "$installed" "$(out)"; fi

run_case removes clean
if [ "$rc" -eq 0 ] && grep -qF "gdal-data=$V" <<<"$installed"; then ok "a plain install that would remove packages is not run; the pinned one is"; \
else fail "plain install would remove (rc $rc)" "$installed" "$(out)"; fi

run_case broken removes
if [ "$rc" -ne 0 ] && [ -z "$installed" ] && grep -q 'ros-jazzy-desktop' "$work/out.txt"; then
  ok "when every way removes packages: nothing is installed and they are listed"; \
else fail "pinned install would remove (rc $rc)" "$installed" "$(out)"; fi

run_case broken broken
if [ "$rc" -ne 0 ] && [ -z "$installed" ] && grep -q 'unmet dependencies' "$work/out.txt"; then
  ok "unmet dependencies: nothing is installed and apt's reason is shown"; \
else fail "unresolvable (rc $rc)" "$installed" "$(out)"; fi

run_case broken clean no
if [ "$rc" -ne 0 ] && [ -z "$installed" ] && grep -q 'unmet dependencies' "$work/out.txt"; then
  ok "no PGDG GDAL on offer: stops with apt's reason"; \
else fail "no PGDG GDAL (rc $rc)" "$installed" "$(out)"; fi

run_case clean broken yes 'openjdk-17-jdk, postgresql-15, postgresql-15-postgis-3, bc'
if [ "$rc" -eq 0 ] && grep -q 'postgresql-15-postgis-3' <<<"$installed"; then ok "the PostGIS package is the one the .deb asks for"; \
else fail "PostGIS name from the .deb (rc $rc)" "$installed" "$(out)"; fi

run_case clean clean yes 'openjdk-17-jdk'
if [ "$rc" -eq 0 ] && [ -z "$installed" ]; then ok "a .deb that needs no PostGIS: nothing to do"; \
else fail "no PostGIS dependency (rc $rc)" "$installed" "$(out)"; fi

run_case clean broken yes "$DEPS18" 100
if [ "$rc" -ne 0 ]; then ok "a failed install is reported"; else fail "failed install returned 0" "$(out)"; fi

# --- takserver must be what dpkg calls installed, not just a folder in /opt
if grep -qE "dpkg-query .*db:Status-Status.* takserver" "$INSTALL"; then ok "install script: asks dpkg whether takserver is installed"; \
else fail "install script: does not ask dpkg whether takserver is installed"; fi

if [ "$fails" -gt 0 ]; then echo "$fails PostGIS check(s) failed"; exit 1; fi
echo "all checks passed"

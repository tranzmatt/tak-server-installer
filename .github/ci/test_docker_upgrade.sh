#!/usr/bin/env bash
# Checks docker/tak-docker-upgrade.sh, the script that moves a Docker install to a newer TAK Server and keeps its users, certificates and data.
#
# The whole script runs against a fake `docker` that keeps the containers as files in a folder, so no Docker, no root and no network are needed:
#   bash .github/ci/test_docker_upgrade.sh
# What matters most: nothing is stopped before everything that can be checked was checked, and a failure after that starts the old version again.
set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 2
UPGRADE="$PWD/docker/tak-docker-upgrade.sh"
fails=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; shift; [ "$#" -gt 0 ] && printf '     %s\n' "$@"; fails=$((fails + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else fail "$name" "$(tail -n 5 "$work/out" 2>/dev/null)"; fi; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
[ -f "$UPGRADE" ] || { fail "$UPGRADE does not exist"; exit 1; }

# --- the functions on their own
# shellcheck source=/dev/null
. "$UPGRADE"
# the script has a fail() of its own
fail() { echo "FAIL $1"; shift; [ "$#" -gt 0 ] && printf '     %s\n' "$@"; fails=$((fails + 1)); }
check "5.9 is lower than 5.10"                  version_lt 5.9-RELEASE-24 5.10-RELEASE-3
check "5.10 is not lower than 5.9"              eval '! version_lt 5.10-RELEASE-3 5.9-RELEASE-24'
check "RELEASE-9 is lower than RELEASE-24"      version_lt 5.9-RELEASE-9 5.9-RELEASE-24
check "a version is not lower than itself"      eval '! version_lt 5.9-RELEASE-24 5.9-RELEASE-24'
check "the installer's functions are found"     load_installer_blocks
check "same or more rows pass"                  eval 'compare_rows "$(printf "cot_router 5\nmission 2")" "$(printf "cot_router 6\nmission 2\nnew_table 0")" > /dev/null'
check "fewer rows in cot_router fail"           eval '! compare_rows "cot_router 5" "cot_router 4" > /dev/null'
check "a table that lost all rows fails"        eval '! compare_rows "$(printf "cot_router 5\nmission 2")" "$(printf "cot_router 5\nmission 0")" > /dev/null'
check "a cleaned-up table passes"               eval 'compare_rows "$(printf "cot_router 5\nmission 9")" "$(printf "cot_router 5\nmission 8")" > /dev/null'

# --- what is copied from the old tak/ folder
(   mkdir -p "$work/carry"/{old,new,base}/{lib,conf,certs} "$work/carry/old/certs/files" "$work/carry/old/logs"; cd "$work/carry" || exit 1
    for d in old new base; do echo "$d" > $d/version.txt; echo x > $d/conf/same.yml; echo x > $d/conf/tuned.yml; echo x > $d/setenv.sh; done
    echo jar > old/engine-5.8.jar; echo jar > base/engine-5.8.jar
    echo mine > old/conf/tuned.yml; echo mine > old/setenv.sh; echo p > old/lib/plugin.jar; echo m > old/my-script.sh; echo l > old/logs/a.log
    echo users > old/UserAuthenticationFile.xml; echo core > old/CoreConfig.xml; echo key > old/certs/files/ca.key; echo y > old/certs/cert-metadata.sh )
carry() { OLD="$work/carry/old" NEW="$work/carry/new" BASE="$work/carry/base" DRY="${1:-}" bash -c "$CARRY_CODE"; }
carry 1 > "$work/out"
check "a dry run copies nothing"                test ! -e "$work/carry/new/CoreConfig.xml"
carry > "$work/out"
n="$work/carry/new"
check "users, settings and certificates are copied" eval 'cmp -s $n/../old/UserAuthenticationFile.xml $n/UserAuthenticationFile.xml && [ -f $n/CoreConfig.xml ] && [ -f $n/certs/files/ca.key ] && [ -f $n/certs/cert-metadata.sh ]'
check "plugins, changed conf/ and added files are copied" eval '[ -f $n/lib/plugin.jar ] && grep -q mine $n/conf/tuned.yml && [ -f $n/my-script.sh ]'
check "a changed TAK script is named, not copied" eval 'grep -qx "not-copied setenv.sh" "$work/out" && grep -qx x $n/setenv.sh'
check "the old version's own files and logs stay behind" eval '[ ! -e $n/engine-5.8.jar ] && [ ! -e $n/logs/a.log ] && grep -qx new $n/version.txt'

# --- fake docker: a container is a file in $FAKE/c with "running" or "stopped" in it
cat > "$work/bin/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$FAKE/log"
C="$FAKE/c"; last="${*: -1}"
new() { case "$1" in old-*|*5.8*) return 1 ;; esac; }
case "$1" in
  info|buildx|network) exit 0 ;;
  ps) ls "$C" ;;
  build) [ -z "${F_BUILD:-}" ]; exit ;;
  logs) echo "log of $last" ;;
  image) case "$*" in *Config.Env*) echo "PGDATA=/var/lib/postgresql/data" ;; *.Id*) [ -f "$FAKE/built" ] && echo sha256:new ;; esac ;;
  rename) [ -f "$C/$2" ] && [ ! -f "$C/$3" ] && mv "$C/$2" "$C/$3" ;;
  stop|start) [ -f "$C/$last" ] || exit 1; [ "$1" = stop ] && echo stopped > "$C/$last" || echo running > "$C/$last" ;;
  rm) rm -f "$C/$last" ;;
  create) while [ $# -gt 0 ]; do [ "$1" = --name ] && echo stopped > "$C/$2"; shift; done ;;
  run)
    case "$*" in
      *"--entrypoint id"*) echo 26 ;;
      *PG_VERSION*) echo "${F_PG:-18}" ;;
      *xmllint*) case "$*" in *5.10-RELEASE-3/tak:/xsd*) [ -z "${F_XML:-}" ] || echo "Schemas validity error : $F_XML" ;; esac ;;
      *'rm -rf'*) for a in "$@"; do case "$a" in *:/base) b="${a%:/base}" ;; NAME=*) nm="${a#NAME=}" ;; esac; done; rm -rf "${b:?}/${nm:?}" ;;
    esac ;;
  inspect)
    [ "$2" = --type ] && { [ -f "$C/$4" ]; exit; }
    [ -f "$C/$last" ] || exit 1
    case "$*" in
      *State.Running*) grep -q running "$C/$last" && echo true || echo false ;;
      *compose.project*) echo "${F_COMPOSE:-}" ;;
      *tak-upgrade.old-tak*) new "$last" && echo old-takserver-5.8-RELEASE-92 ;;
      *tak-upgrade.old-db*) new "$last" && echo old-takserver-db-5.8-RELEASE-92 ;;
      *'"/opt/tak"'*) echo "$FAKE/inst/takserver-docker-hardened-5.8-RELEASE-92/tak" ;;
      *PortBindings*) echo ":8089:8089/tcp" ;;
      *'.RW'*) echo "bind||/x|/opt/tak|true" ;;
      *Mounts*) echo "bind||$FAKE/inst/tak-db-data|/var/lib/postgresql/data" ;;
      *Networks*) echo takserver-5.8-RELEASE-92 ;;
      *'{{.Image}}'*) echo sha256:old ;;
      *Memory*) echo 0 ;;
    esac ;;
  exec)
    shift; while :; do case "$1" in -u) shift 2 ;; -i) shift ;; *) break ;; esac; done
    c="$1"; q="$*"; grep -q running "$C/$c" 2>/dev/null || exit 1
    case "$q" in
      *version.txt*) echo 5.8-RELEASE-92 ;;
      *pg_dumpall*) [ -n "${F_DUMP:-}" ] || echo "-- PostgreSQL database cluster dump complete" ;;
      *"show data_directory"*) echo /var/lib/postgresql/data ;;
      *server_version_num*) echo 180007 ;;
      *pg_database_size*) echo 1000 ;;
      *pg_tablespace*) echo 0 ;;
      *revocation_date*) echo "${F_REVOKED:-0}" ;;
      *"where not success"*) echo 0 ;;
      *"max(version"*) if new "$c"; then echo "${F_SCHEMA:-109}"; else echo 106; fi ;;
      *query_to_xml*) if new "$c"; then echo "cot_router ${F_ROWS:-7}"; else echo "cot_router 7"; fi ;;
      *"select 1"*) echo 1 ;;
      *pg_stat_activity*) if new "$c" && [ -n "${F_NOCONN:-}" ]; then echo 0; else echo 3; fi ;;
      *s_client*) if new "$c"; then echo "FP ${F_CERT:-A}"; else echo "FP A"; fi ;;
      *api/version*) if new "$c"; then echo 5.10-RELEASE-3-HEAD; else echo 5.8-RELEASE-92-HEAD; fi ;;
      *"certs/files || exit 2"*) echo 0 ;;
    esac ;;
esac
exit 0
FAKE
chmod +x "$work/bin/docker"

# The new version is 5.10: a script that compares versions as text would call it older than 5.8.
python3 - "$work" <<'PY'
import io, sys, zipfile
jar = io.BytesIO()
with zipfile.ZipFile(jar, "w") as j:
    for v in (9, 106, 109): j.writestr(f"db/migration/V{v}__x.sql", "")
def bundle(path, version):
    top = f"takserver-docker-hardened-{version}/"
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(top, ""); z.writestr(top + "tak/version.txt", version)
        z.writestr(top + "tak/CoreConfig.xsd", ""); z.writestr(top + "tak/db-utils/SchemaManager.jar", jar.getvalue())
        z.writestr(top + "docker/Dockerfile.hardened-takserver", "FROM x\n"); z.writestr(top + "docker/Dockerfile.hardened-takserver-db", "FROM x\n")
for v in ("5.10-RELEASE-3", "5.7-RELEASE-1"): bundle(f"{sys.argv[1]}/takserver-docker-hardened-{v}.zip", v)
PY
ZIP="$work/takserver-docker-hardened-5.10-RELEASE-3.zip"

reset() {
  rm -rf "$work/f"; export FAKE="$work/f"
  mkdir -p "$FAKE/c" "$FAKE/inst/takserver-docker-hardened-5.8-RELEASE-92/tak" "$FAKE/inst/tak-db-data"
  echo running > "$FAKE/c/takserver-5.8-RELEASE-92"; echo running > "$FAKE/c/takserver-db-5.8-RELEASE-92"; : > "$FAKE/log"
}
up() { env PATH="$work/bin:$PATH" UPGRADE_POLL_SECONDS=0 "$@" > "$work/out" 2>&1 < /dev/null; }
state() { (cd "$FAKE/c" && for c in *; do echo "$c=$(cat "$c")"; done) | sort | tr '\n' ' '; }
OLD_UP="takserver-5.8-RELEASE-92=running takserver-db-5.8-RELEASE-92=running "
NEW_UP="old-takserver-5.8-RELEASE-92=stopped old-takserver-db-5.8-RELEASE-92=stopped takserver-5.10-RELEASE-3=running takserver-db-5.10-RELEASE-3=running "
never_stopped() { [ "$(state)" = "$OLD_UP" ] && ! grep -qE '^docker (stop|rename|rm) ' "$FAKE/log"; }
put_back()      { [ "$(state)" = "$OLD_UP" ] && grep -q '^docker stop' "$FAKE/log"; }

reset; up bash "$UPGRADE" --yes "$ZIP"; rc=$?
check "5.8 to 5.10 works"                                       eval '[ $rc -eq 0 ] && [ "$(state)" = "$NEW_UP" ]'
check "the database files are copied, not moved or shared"      eval 'grep -q "cp -a \"/src" "$FAKE/log" && grep -q "create .*tak-db-data-5.10-RELEASE-3:/var/lib/postgresql/data" "$FAKE/log"'
check "the database container gets no -it (it would wait at TAK's erase question)" eval '! grep "^docker create.*takserver-db:" "$FAKE/log" | grep -q -- " -it "'
check "the schema upgrade is run"                               grep -q 'SchemaManager.jar upgrade' "$FAKE/log"
check "the ports are the same"                                  grep -q '^docker create.*-p 8089:8089/tcp.*takserver:5.10' "$FAKE/log"
up bash "$UPGRADE" --yes --rollback; rc=$?
check "--rollback starts the old version and keeps the new one" eval '[ $rc -eq 0 ] && [ "$(state)" = "${OLD_UP}undone-takserver-5.10-RELEASE-3=stopped undone-takserver-db-5.10-RELEASE-3=stopped " ]'

reset; up F_ROWS=0 bash "$UPGRADE" --yes --fresh "$ZIP"; rc=$?
check "--fresh works with an empty database"                    eval '[ $rc -eq 0 ] && [ "$(state)" = "$NEW_UP" ] && ! grep -q "cp -a \"/src" "$FAKE/log"'
reset; up F_REVOKED=2 bash "$UPGRADE" --yes --fresh "$ZIP"
check "--fresh warns about revoked certificates"                grep -q '2 certificate(s) were revoked' "$work/out"
reset; up F_PG=19 bash "$UPGRADE" --yes "$ZIP"; rc=$?
check "a newer PostgreSQL major version loads the backup"       eval '[ $rc -eq 0 ] && [ "$(state)" = "$NEW_UP" ] && grep -q "drop database cot" "$FAKE/log" && ! grep -q "cp -a \"/src" "$FAKE/log"'
reset; up bash "$UPGRADE" --rehearse "$ZIP"; rc=$?
check "--rehearse never stops the server and cleans up"         eval '[ $rc -eq 0 ] && [ "$(state)" = "$OLD_UP" ] && ! grep -qE "^docker (stop|rename)" "$FAKE/log" && [ ! -e "$FAKE/inst/tak-upgrade-rehearsal" ]'
check "the rehearsal network is closed and no port is published" eval 'grep -q "network create --internal" "$FAKE/log" && ! grep -q "^docker create.* -p " "$FAKE/log"'

refused() { local name="$1"; shift; reset; up "$@"; rc=$?; check "refused, nothing stopped: $name" eval '[ $rc -ne 0 ] && never_stopped'; }
refused "an older version"            bash "$UPGRADE" --yes "$work/takserver-docker-hardened-5.7-RELEASE-1.zip"
refused "no answer to the question"   bash "$UPGRADE" "$ZIP"
refused "an image that does not build" env F_BUILD=1 bash "$UPGRADE" --yes "$ZIP"
refused "a Compose install"           env F_COMPOSE=x bash "$UPGRADE" --yes "$ZIP"
refused "settings the new version does not accept" env F_XML=trustAllHosts bash "$UPGRADE" --yes "$ZIP"
refused "an older PostgreSQL"         env F_PG=17 bash "$UPGRADE" --yes "$ZIP"
reset; up F_XML=x bash "$UPGRADE" --yes --ignore-config "$ZIP"; rc=$?
check "--ignore-config goes on"       eval '[ $rc -eq 0 ] && [ "$(state)" = "$NEW_UP" ]'

broken() { local name="$1"; shift; reset; up "$@" bash "$UPGRADE" --yes "$ZIP"; rc=$?; check "the old version is started again: $name" eval '[ $rc -ne 0 ] && put_back'; }
broken "the backup is not complete"            F_DUMP=1
broken "the schema upgrade did not finish"     F_SCHEMA=107
broken "rows are missing"                      F_ROWS=3
broken "TAK Server does not connect"           F_NOCONN=1
broken "a port shows another certificate"      F_CERT=B
up bash "$UPGRADE" --yes "$ZIP"; rc=$?
check "a second try after a failure works"     eval '[ $rc -eq 0 ] && [ "$(state)" = "$NEW_UP" ]'

echo
if [ "$fails" -eq 0 ]; then echo "all upgrade checks passed"; else echo "$fails check(s) failed"; exit 1; fi

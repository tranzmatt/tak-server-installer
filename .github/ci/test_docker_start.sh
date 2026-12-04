#!/usr/bin/env bash
# Checks docker/tak-docker-start.sh, the script that starts a TAK Server Docker install in order and waits until it works.
#
# "docker start takserver-db-<VERSION> takserver-<VERSION>" starts both at once and waits for nothing, so TAK Server can come up
# while PostgreSQL is still starting or recovering. The script starts the database, waits until PostgreSQL answers, starts TAK Server,
# and waits until TAK Server holds a database connection and answers on its ports. The check runs it against a fake `docker` that logs
# every call, and a local listener for the port check, so no Docker, no root and no network are needed:
#   bash .github/ci/test_docker_start.sh
set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 2
START=docker/tak-docker-start.sh
STOP=docker/tak-docker-stop.sh
INSTALL=docker/tak-docker-install.sh
fails=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; shift; [ "$#" -gt 0 ] && printf '     %s\n' "$@"; fails=$((fails + 1)); }

work=$(mktemp -d)
listener_pid=""
trap '[ -n "$listener_pid" ] && kill "$listener_pid" 2>/dev/null; rm -rf "$work"' EXIT
mkdir "$work/bin"

[ -f "$START" ] || { fail "$START does not exist: docker start of both containers does not wait for PostgreSQL"; echo "$fails check(s) failed"; exit 1; }

# --- the script is stored executable (a user's chmod +x must not show up as a change for git pull, ops #731)
mode=$(git ls-files -s -- "$START" | awk '{print $1}')
if [ "$mode" = "100755" ]; then ok "$START is stored as 100755"; else fail "$START is stored as '${mode:-untracked}', expected 100755 (git add it, then git update-index --chmod=+x)"; fi

# --- a local TCP listener stands in for TAK Server's published ports
python3 - "$work/port" <<'PY' &
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0)); s.listen(16)
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
while True:
    c, _ = s.accept(); c.close()
PY
listener_pid=$!
for _ in $(seq 1 50); do [ -s "$work/port" ] && break; sleep 0.1; done
OPEN_PORT=$(cat "$work/port" 2>/dev/null)
[ -n "$OPEN_PORT" ] || { fail "could not start the local listener"; echo "$fails check(s) failed"; exit 1; }
CLOSED_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')

# --- fake docker. FAKE_LOG gets every call. State lives in files in $FAKE_STATE so "start" changes what "inspect" says.
cat > "$work/bin/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$FAKE_LOG"
case "$1" in
  info) exit 0 ;;
  ps) printf '%s\n' $FAKE_NAMES ;;
  inspect)
    case "$*" in
      *State.Running*)
        for a in "$@"; do c="$a"; done
        [ -e "$FAKE_STATE/$c.up" ] && echo true || echo false ;;
      *) [ -n "${FAKE_NO_DB:-}" ] && case "$*" in *takserver-db-*) exit 1 ;; esac; exit 0 ;;
    esac ;;
  start|restart)
    for a in "$@"; do c="$a"; done
    case "$c" in
      takserver-db-*) [ -z "${FAKE_DBSTART_FAIL:-}" ] || exit 1 ;;
      *) [ -z "${FAKE_TAKSTART_FAIL:-}" ] || exit 1 ;;
    esac
    touch "$FAKE_STATE/$c.up"; echo "$c" ;;
  exec)
    shift; [ "$1" = "-u" ] && shift 2
    c="$1"; shift
    [ -e "$FAKE_STATE/$c.up" ] || exit 1
    case "$*" in
      *"select 1"*) [ -n "${FAKE_DB_NEVER:-}" ] && exit 2; echo 1 ;;
      *martiuser*)
        tak=$(ls "$FAKE_STATE" | grep -E '^takserver-[0-9].*\.up$' || true)
        if [ -n "$tak" ] && [ -z "${FAKE_NO_CONN:-}" ]; then echo 3; else echo 0; fi ;;
    esac ;;
esac
exit 0
FAKE
chmod +x "$work/bin/docker"
export PATH="$work/bin:$PATH" START_POLL_SECONDS=0

new_box() {   # a fresh fake install, both containers stopped; docker calls are logged in $work/$1.log
  FAKE_LOG="$work/$1.log"; : > "$FAKE_LOG"
  FAKE_STATE="$work/$1.state"; mkdir -p "$FAKE_STATE"
  FAKE_NAMES="takserver-db-5.8-RELEASE-75 takserver-5.8-RELEASE-75"
  START_PORTS="$OPEN_PORT"
  export FAKE_LOG FAKE_STATE FAKE_NAMES START_PORTS
  unset FAKE_DBSTART_FAIL FAKE_TAKSTART_FAIL FAKE_DB_NEVER FAKE_NO_CONN FAKE_NO_DB
}
up() { touch "$FAKE_STATE/$1.up"; }
at() { grep -n -m1 -E -- "$2" "$work/$1.log" | cut -d: -f1; }   # line of the first call matching $2 (empty if none)
has() { grep -qE -- "$2" "$work/$1.log"; }
run() { bash "$START" "$@" > "$work/out.txt" 2>&1; }
DBC=takserver-db-5\\.8-RELEASE-75
TAKC=takserver-5\\.8-RELEASE-75

# --- 1. the good case: database, PostgreSQL answers, TAK Server, TAK Server connects, ports answer
new_box t1
run; rc=$?
dbs=$(at t1 "^docker start $DBC\$"); q=$(at t1 "exec -u postgres $DBC psql -d cot -tAc select 1\$"); taks=$(at t1 "^docker start $TAKC\$"); conn=$(at t1 'martiuser')
if [ "$rc" -eq 0 ] && grep -q 'TAK Server is up' "$work/out.txt"; then ok "a stopped install starts and the script says TAK Server is up (exit 0)"; else fail "the start did not finish (exit $rc)" "$(tail -n 6 "$work/out.txt")"; fi
if [ -n "$dbs" ] && [ -n "$q" ] && [ -n "$taks" ] && [ -n "$conn" ] && [ "$dbs" -lt "$q" ] && [ "$q" -lt "$taks" ] && [ "$taks" -lt "$conn" ]; then
  ok "order: start the database, PostgreSQL answers a query, start TAK Server, then wait for its database connection"
else fail "wrong order (db start $dbs, query $q, TAK start $taks, connection check $conn)" "$(cat "$work/t1.log")"; fi
if ! has t1 '^docker (rm|kill|rename|create|run|volume|rmi|stop)'; then ok "it only starts containers: nothing removed, stopped or recreated"; else fail "the script changed more than a start" "$(cat "$work/t1.log")"; fi

# --- 2. PostgreSQL never answers: TAK Server is not started
new_box t2; export FAKE_DB_NEVER=1
run; rc=$?
if [ "$rc" -ne 0 ] && ! has t2 "^docker start $TAKC\$" && grep -q 'TAK Server was not started' "$work/out.txt"; then ok "PostgreSQL never answers: TAK Server is left stopped and the script says so"; else fail "TAK Server was started without a working database (exit $rc)" "$(cat "$work/t2.log")"; fi

# --- 3. the database container will not start
new_box t3; export FAKE_DBSTART_FAIL=1
run; rc=$?
if [ "$rc" -ne 0 ] && ! has t3 "^docker start $TAKC\$"; then ok "the database container does not start: TAK Server is not started"; else fail "a failed database start went on to TAK Server (exit $rc)"; fi

# --- 4. TAK Server never connects to the database, or never answers on its ports: not reported as up
new_box t4; export FAKE_NO_CONN=1
run; rc=$?
if [ "$rc" -ne 0 ] && ! grep -q 'TAK Server is up' "$work/out.txt" && grep -q 'not connected to the database' "$work/out.txt"; then ok "TAK Server never connects to the database: exit not 0, and it says so"; else fail "a TAK Server without a database connection was reported as up (exit $rc)"; fi
new_box t5; START_PORTS="$OPEN_PORT $CLOSED_PORT"; export START_PORTS
run; rc=$?
if [ "$rc" -ne 0 ] && ! grep -q 'TAK Server is up' "$work/out.txt" && grep -q 'does not answer' "$work/out.txt"; then ok "a port does not answer: exit not 0, and it says so"; else fail "a closed port was reported as up (exit $rc)"; fi

# --- 5. parts already running
new_box t6; up takserver-db-5.8-RELEASE-75; up takserver-5.8-RELEASE-75
run; rc=$?
if [ "$rc" -eq 0 ] && ! has t6 '^docker (start|restart)' && grep -q 'already running' "$work/out.txt"; then ok "both already running: nothing is started or restarted, and it still checks TAK Server works (exit 0)"; else fail "an install that was already up was handled wrongly (exit $rc)" "$(cat "$work/t6.log")"; fi
new_box t7; up takserver-5.8-RELEASE-75
run; rc=$?
dbs=$(at t7 "^docker start $DBC\$"); rs=$(at t7 "^docker restart -t [0-9]+ $TAKC\$")
if [ "$rc" -eq 0 ] && [ -n "$dbs" ] && [ -n "$rs" ] && [ "$dbs" -lt "$rs" ]; then ok "TAK Server running without its database: the database starts, then TAK Server is restarted"; else fail "a TAK Server running without its database was not restarted after the database (exit $rc)" "$(cat "$work/t7.log")"; fi
new_box t8; up takserver-db-5.8-RELEASE-75
run; rc=$?
if [ "$rc" -eq 0 ] && ! has t8 "^docker start $DBC\$" && has t8 "^docker start $TAKC\$"; then ok "database already running: only TAK Server is started"; else fail "a running database was handled wrongly (exit $rc)" "$(cat "$work/t8.log")"; fi

# --- 6. refuses to guess
new_box t9; FAKE_NAMES="takserver-5.8-RELEASE-75 takserver-5.7-RELEASE-43 takserver-db-5.8-RELEASE-75"; export FAKE_NAMES
run; rc=$?
if [ "$rc" -ne 0 ] && grep -q -- '--container' "$work/out.txt" && ! has t9 '^docker start'; then ok "two TAK Server containers: it asks for --container and starts nothing"; else fail "two containers were not refused (exit $rc)"; fi
new_box t10; FAKE_NAMES=""; export FAKE_NAMES
run; rc=$?
if [ "$rc" -ne 0 ] && grep -q 'No TAK Server container found' "$work/out.txt" && ! has t10 '^docker start'; then ok "no TAK Server container: it says so and starts nothing"; else fail "a machine with no TAK Server container was not refused (exit $rc)"; fi
new_box t11; export FAKE_NO_DB=1
run; rc=$?
if [ "$rc" -ne 0 ] && grep -q 'does not exist' "$work/out.txt" && ! has t11 '^docker start'; then ok "a TAK Server container without its database container: refused before anything is started"; else fail "a missing database container was not refused (exit $rc)" "$(cat "$work/t11.log")"; fi
new_box t12
run --container takserver-5.8-RELEASE-75; rc=$?
if [ "$rc" -eq 0 ] && has t12 "^docker start $TAKC\$"; then ok "--container NAME works"; else fail "--container did not work (exit $rc)"; fi
new_box t13
run --bogus; rc=$?
if [ "$rc" -eq 2 ] && ! has t13 '^docker start'; then ok "an unknown option is refused"; else fail "an unknown option was accepted (exit $rc)"; fi

# --- 7. the places a user reads the start command point at the script
if grep -qE '^echo "[[:space:]]*Start:.*tak-docker-start\.sh' "$INSTALL"; then ok "the installer's closing summary points at tak-docker-start.sh for starting"; else fail "the installer summary does not point at tak-docker-start.sh"; fi
if grep -q 'tak-docker-start\.sh' "$STOP"; then ok "tak-docker-stop.sh says to start again with tak-docker-start.sh"; else fail "tak-docker-stop.sh does not mention tak-docker-start.sh"; fi
if grep -q 'tak-docker-start\.sh' DEPLOYMENT-GUIDE.md; then ok "DEPLOYMENT-GUIDE.md describes tak-docker-start.sh"; else fail "DEPLOYMENT-GUIDE.md does not mention tak-docker-start.sh"; fi

if [ "$fails" -gt 0 ]; then echo "$fails check(s) failed"; exit 1; fi
echo "docker start checks passed"

#!/bin/bash
#==========================================================================
# Upgrade a TAK Server Docker install to a newer TAK Server (5.8 to 5.9, 5.9 to 5.10, ...) and keep its certificates, users,
# settings and data.
#
# Usage (no sudo needed for a user in the docker group):
#   ./docker/tak-docker-upgrade.sh --rehearse /path/to/takserver-docker-hardened-<version>.zip    try it on a copy first
#   ./docker/tak-docker-upgrade.sh /path/to/takserver-docker-hardened-<version>.zip               upgrade
#   ./docker/tak-docker-upgrade.sh --rollback                                                     go back to the version before
#
#   --fresh            start with an empty database: users, certificates and settings are kept; messages, missions and data packages are not
#   --rehearse         do the whole upgrade on a copy, on a closed Docker network, then delete the copy. TAK Server keeps running.
#   --rollback         stop the upgraded server and start the old one again. What came in after the upgrade is not in the old one.
#   --yes              do not ask before stopping TAK Server
#   --container NAME   the TAK Server container (only needed when there is more than one)
#   --ignore-config    go on when the new version's CoreConfig.xsd does not accept your CoreConfig.xml
#
# What it does:
#   1. unzips the new version next to the old one and builds its images. TAK Server keeps running.
#   2. stops TAK Server, writes a full database backup, and makes a COPY of the database for the new version. When the new version has
#      another PostgreSQL major version, the copy is made by loading the backup.
#   3. copies certificates, users, CoreConfig.xml, plugins and changed settings to the new version, and lists what it did not copy.
#   4. starts the new version with the same ports, upgrades the database schema, and checks rows, schema, certificates and the admin API.
#      If a check fails it starts the old version again.
# The old containers, folder and database are never changed, only stopped and renamed (old-takserver-...).
# The new version goes next to the old one, or in ~/tak-docker when you cannot write there (an old install made with sudo).
#
# Nothing about a TAK Server version is written down here: the version, PostgreSQL version, database folder and newest schema are read from the
# ZIP and the images. A bundle that is laid out in a way this script does not know is refused before TAK Server stops.
#==========================================================================

RED='\033[0;31m'
GRN='\033[0;32m'
YEL='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GRN}[+]${NC} $1"; }
warn() { echo -e "${YEL}[!]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1" >&2; }

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
POLL="${UPGRADE_POLL_SECONDS:-5}"
MARK=".tak-upgrade-unfinished"      # in a folder this script made and has not finished with: only such a folder is ever deleted

# The installer's own functions (which Dockerfile, its patches, the WAL fix, the health list), so both scripts build the same images and a
# fix made in the installer for a later TAK Server works here too.
load_installer_blocks() {
    local block code src="$SCRIPT_DIR/tak-docker-install.sh"
    for block in as_root wal_archive db_dockerfile app_dockerfile prune_health_list lock_key_files; do
        code=$(sed -n "/^# BEGIN ${block}\$/,/^# END ${block}\$/p" "$src" 2>/dev/null)
        [ -n "$code" ] || { err "Could not read '$block' from $src. Run this script from a full copy of the repo."; return 1; }
        eval "$code"
    done
}

# 0 when version $1 is lower than version $2. Compares numbers as numbers: 5.9 is lower than 5.10.
version_lt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }

wait_until() {          # SECONDS COMMAND...: runs COMMAND every $POLL seconds until it succeeds
    local max="$1" waited=0; shift
    while [ "$waited" -lt "$max" ]; do
        "$@" && return 0
        sleep "$POLL"
        waited=$((waited + POLL))
        [ "$POLL" -eq 0 ] && waited=$((waited + 1))
    done
    return 1
}

sql()        { $DOCKER exec -u postgres "$1" psql -d "${3:-cot}" -XtAc "$2" 2>/dev/null; }
running()    { [ "$($DOCKER inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]; }
exists()     { $DOCKER inspect --type container "$1" > /dev/null 2>&1; }
db_answers() { [ "$(sql "$1" 'select 1' | tr -d '[:space:]')" = "1" ]; }
schema_of()  { sql "$1" "select coalesce(max(version::int), 0) from schema_version where success and version ~ '^[0-9]+\$'" | tr -d '[:space:]'; }
# A root shell in a throwaway container without network. File work goes through it, because the files belong to the containers' users.
# Arguments: IMAGE SCRIPT DOCKER_OPTIONS...
root_sh() {
    local image="$1" code="$2"; shift 2
    $DOCKER run --rm -u 0:0 --network none --security-opt label=disable "$@" --entrypoint bash "$image" -c "$code"
}

# "table rows" for every table, sorted.
table_rows() {
    sql "$1" "select c.relname || ' ' || (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text
              from pg_class c where c.relkind = 'r' and c.relnamespace = 'public'::regnamespace and c.relname not in ('schema_version', 'spatial_ref_sys') order by 1"
}

# Compares two table_rows lists. Returns 1 when cot_router has fewer rows, or a table that had rows is empty. A smaller table is only
# reported: a schema upgrade may remove duplicates. A table that is gone is reported too (a schema upgrade may drop one).
compare_rows() {
    awk 'NR == FNR { after[$1] = $2; next }
         !($1 in after) { if ($2 > 0) print "  table " $1 " (" $2 " rows) is gone"; if ($1 == "cot_router") bad = 1; next }
         after[$1] + 0 < $2 + 0 { print "  table " $1 ": " $2 " rows before, " after[$1] " after"; if ($1 == "cot_router" || after[$1] + 0 == 0) bad = 1 }
         END { exit bad }' <(printf '%s\n' "$2") <(printf '%s\n' "$1")
}

# The newest schema version in a SchemaManager.jar (db/migration/V109__name.sql). Prints nothing when the jar is laid out another way.
jar_schema() { unzip -Z1 "$1" 2>/dev/null | sed -nE 's#^(.*/)?V([0-9]+)__.*#\2#p' | sort -n | tail -1; }

schema_manager_idle() { # no SchemaManager runs in container $1 (the images have no ps)
    ! $DOCKER exec -u 0 "$1" bash -c 'for p in /proc/[0-9]*; do [ "$p" = "/proc/$$" ] || tr "\0" " " < "$p/cmdline" 2>/dev/null; done' 2>/dev/null | grep -q 'jar SchemaManager'
}
fresh_db_ready() { db_answers "$1" && [ "$(schema_of "$1")" = "$2" ] && schema_manager_idle "$1"; }

# TAK's own start script in the database image asks "Type 'erase' ..." when the database exists. In a container made with -it it waits there
# for ever, and the schema upgrade that comes after it never runs. So the new container is made without -it, and the upgrade is run here too.
upgrade_schema() {
    local db="$1" want="$2" out now failed
    wait_until 300 schema_manager_idle "$db" || { err "SchemaManager is still running after 5 minutes."; return 1; }
    out=$($DOCKER exec "$db" bash -c 'cd /opt/tak/db-utils && java -jar SchemaManager.jar upgrade' 2>&1) \
        || { err "The database schema upgrade failed:"; printf '%s\n' "$out" | tail -15 >&2; return 1; }
    now=$(schema_of "$db")
    failed=$(sql "$db" 'select count(*) from schema_version where not success' | tr -d '[:space:]')
    if [ "$failed" != "0" ] || ! [[ "$now" =~ ^[0-9]+$ ]] || [ "$now" -lt "$want" ]; then
        err "The database schema is at version ${now:-?} (${failed:-?} failed steps). This TAK Server needs ${want}."
        printf '%s\n' "$out" | tail -15 >&2
        return 1
    fi
    log "Database schema: version ${now}"
}

tak_connected() {
    local n
    n=$(sql "$1" "select count(*) from pg_stat_activity where usename = 'martiuser' and application_name not like 'psql%'" | tr -d '[:space:]')
    [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt 0 ]
}
# The fingerprint of the certificate that port $2 shows, asked inside container $1. Nothing when there is no TLS answer.
port_cert() {
    $DOCKER exec "$1" bash -c "timeout 10 openssl s_client -connect 127.0.0.1:$2 < /dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null" 2>/dev/null
}
same_cert() { [ "$(port_cert "$1" "$2")" = "$3" ]; }
# The version TAK Server gives to its admin certificate on 8443. Uses the two variables the installer gives the container for its health check.
api_version() {
    $DOCKER exec "$1" bash -c '[ -n "$ADMIN_CERT_NAME" ] && curl -sk -m 15 --cert-type P12 --cert "/opt/tak/certs/files/$ADMIN_CERT_NAME.p12:$ADMIN_CERT_PASS" https://localhost:8443/Marti/api/version' 2>/dev/null
}
api_is() { case "$(api_version "$1")" in *"$2"*) return 0 ;; esac; return 1; }

# Shuts PostgreSQL down before its container: the container's main process ignores the stop signal (see tak-docker-stop.sh).
stop_db() {
    local dir
    dir=$(sql "$1" 'show data_directory' | tr -d '[:space:]')
    $DOCKER exec -u postgres "$1" pg_ctl -D "${dir:-/nowhere}" stop -m fast -w -t 300 > /dev/null 2>&1 \
        || { [ "${2:-}" != must ] || return 1; }
    $DOCKER stop -t 10 "$1" > /dev/null
}

# Copies what belongs to this install from the old tak/ folder to the new one. Runs in the old TAK Server image, which still holds the files
# as they were shipped: a file that differs from them, or is not among them, was changed or added here. DRY=1 only lists.
# Prints "copied FILE" (beyond the usual ones) and "not-copied FILE".
read -r -d '' CARRY_CODE <<'CARRY_EOF' || true
cd "$OLD" || exit 1
put() { [ -n "$DRY" ] || { mkdir -p "$NEW/$(dirname "$1")" && cp -a "$1" "$NEW/$1"; } || exit 1; }
for f in CoreConfig.xml UserAuthenticationFile.xml TAKIgniteConfig.xml certs/cert-metadata.sh; do
    [ ! -e "$f" ] || put "$f"
done
if [ -z "$DRY" ]; then
    mkdir -p "$NEW/certs/files" && cp -a certs/files/. "$NEW/certs/files/" && chown --reference=certs/files "$NEW/certs/files" \
        && chmod --reference=certs/files "$NEW/certs/files" || exit 1
fi
shipped=""; [ ! -f "$BASE/version.txt" ] || shipped=1
find . \( -path ./certs/files -o -path ./logs -o -path ./work -o -path ./ignite -o -path ./health -o -name '*-tmp-work' \) -prune -o -type f -print \
  | sed 's#^\./##' | sort | while IFS= read -r f; do
    case "$f" in
        CoreConfig.xml|UserAuthenticationFile.xml|TAKIgniteConfig.xml|certs/cert-metadata.sh|*.backup|version.txt) continue ;;
    esac
    if [ -f "$BASE/$f" ] && cmp -s "$f" "$BASE/$f"; then continue; fi
    if [ -f "$NEW/$f" ] && cmp -s "$f" "$NEW/$f"; then continue; fi
    case "$f" in
        lib/*|conf/*|mission-archive/*|webcontent/*) put "$f"; echo "copied $f"; continue ;;
    esac
    if [ -n "$shipped" ] && [ ! -e "$BASE/$f" ] && [ ! -e "$NEW/$f" ]; then put "$f"; echo "copied $f"; else echo "not-copied $f"; fi
done
CARRY_EOF
carry_over() {  # IMAGE OLD_TAK NEW_TAK [DRY]
    root_sh "$1" "$CARRY_CODE" -e OLD=/old -e NEW=/new -e BASE=/opt/tak -e DRY="${4:-}" -v "$2":/old:ro -v "$3":/new
}

# Deletes folder $2 (a plain name) in folder $1 through a root container.
remove_dir() {
    case "$2" in ''|.*|*/*) err "Will not delete '$2'."; return 1 ;; esac
    [ ! -e "$1/$2" ] || root_sh "$HELPER_IMAGE" "rm -rf -- \"/base/\$NAME\"" -e NAME="$2" -v "$1":/base
}

# Fills the array RUN_ARGS with the options of container $1 that a new container must have too: environment set by hand, extra folders,
# restart policy, memory limit, and (unless rehearsing) the published ports. The folders /opt/tak and $2 are left out.
copy_run_args() {
    local c="$1" skip="$2" image line p
    RUN_ARGS=()
    image=$($DOCKER inspect -f '{{.Image}}' "$c")
    while IFS= read -r line; do
        [ -n "$line" ] && RUN_ARGS+=(-e "$line")
    done < <(grep -vxFf <($DOCKER image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$image" | grep .) \
                        <($DOCKER inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c"))
    while IFS='|' read -r type name src dest rw; do
        case "$dest" in ''|/opt/tak|"$skip") continue ;; esac
        [ "$type" = volume ] && src="$name"
        if [ "$REHEARSE" = true ] || [ "$rw" != true ]; then RUN_ARGS+=(-v "$src:$dest:ro"); else RUN_ARGS+=(-v "$src:$dest"); fi
    done < <($DOCKER inspect -f '{{range .Mounts}}{{.Type}}|{{.Name}}|{{.Source}}|{{.Destination}}|{{.RW}}{{println}}{{end}}' "$c")
    [ "$REHEARSE" = true ] && return 0
    while IFS= read -r p; do
        [ -n "$p" ] && RUN_ARGS+=(-p "${p#:}")
    done < <($DOCKER inspect -f '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}}:{{.HostPort}}:{{$p}}{{println}}{{end}}{{end}}' "$c")
    p=$($DOCKER inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$c")
    case "$p" in ''|no) ;; *) RUN_ARGS+=(--restart "$p") ;; esac
    p=$($DOCKER inspect -f '{{.HostConfig.Memory}}' "$c")
    case "$p" in ''|0) ;; *) RUN_ARGS+=(--memory "$p") ;; esac
}

networks_of() { $DOCKER inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{println $k}}{{end}}' "$1" | grep .; }
join_other_networks() {     # puts container $2 on every network of container $1 after the first (the new container has the first)
    local n
    for n in $(networks_of "$1" | tail -n +2); do $DOCKER network connect "$n" "$2" || return 1; done
}

# Starts the old containers $1 (TAK Server) and $2 (database) and waits until they work.
start_old() {
    $DOCKER start "$2" > /dev/null && wait_until 300 db_answers "$2" || { err "The old database does not answer. Look at: docker logs $2"; return 1; }
    $DOCKER start "$1" > /dev/null && wait_until 600 tak_connected "$2" || { err "The old TAK Server did not connect to its database. Look at: docker logs $1"; return 1; }
}

# Takes the failed (or rehearsed) new version away. In a real upgrade it then puts the old one back. STAGE says how far the upgrade came.
undo() {
    local c logfile="$BASE_DIR/tak-upgrade-failed-$STAMP.log"
    trap '' INT TERM
    for c in "$NEW_DB" "$NEW_TAK"; do
        if [ "$STAGE" = old-renamed ] && exists "$c"; then
            [ "$REHEARSE" = true ] && [ "$RESULT" = ok ] || ( umask 077; echo "=== $c"; $DOCKER logs --tail 400 "$c" 2>&1 ) >> "$logfile"
            $DOCKER rm -f -v "$c" > /dev/null 2>&1
        fi
    done
    if [ "$REHEARSE" = true ]; then
        $DOCKER network rm "$NET" > /dev/null 2>&1
        return 0
    fi
    [ ! -f "$logfile" ] || echo "  Log of the new version: $logfile   (more in $NEW_TAK_DIR/logs)" >&2
    [ "$STAGE" != running ] || return 0
    warn "Starting the old TAK Server again ..."
    exists "$TAK" || $DOCKER rename "$OLD_TAK" "$TAK"
    exists "$DB" || $DOCKER rename "$OLD_DB" "$DB"
    if start_old "$TAK" "$DB"; then
        err "The upgrade did not work. TAK Server ${OLD_VERSION} is running again with all its data."
    else
        err "The upgrade did not work, and the old version needs a look. Its data is unchanged. Start it with: $SCRIPT_DIR/tak-docker-start.sh --container $TAK"
    fi
}
fail() { err "$1"; undo; return 1; }

# --rollback: the upgraded TAK Server container carries the names of the two old containers as labels.
roll_back() {
    local tak="$1" db="$2" old_tak old_db answer=""
    old_tak=$($DOCKER inspect -f '{{index .Config.Labels "tak-upgrade.old-tak"}}' "$tak")
    old_db=$($DOCKER inspect -f '{{index .Config.Labels "tak-upgrade.old-db"}}' "$tak")
    if [ -z "$old_tak" ] || ! exists "$old_tak" || ! exists "$old_db"; then
        err "$tak was not made by this script, or its old containers were removed. Nothing was changed."
        return 1
    fi
    local back_tak="${old_tak#old-}" back_db="${old_db#old-}"
    if exists "undone-$tak" || exists "undone-$db" || exists "$back_tak" || exists "$back_db"; then
        err "A container named undone-$tak, undone-$db, $back_tak or $back_db already exists. Remove or rename it first."
        return 1
    fi
    echo "  This stops $tak and starts $back_tak with its data as it was just before the upgrade."
    echo "  Everything that came in since (messages, new users, new certificates) stays in the stopped $tak."
    if [ "$ASSUME_YES" != true ]; then
        read -r -p "  Go back to $back_tak now? [y/N] " answer || true
        case "$answer" in y|Y|yes|YES) ;; *) echo "  Nothing was changed."; return 1 ;; esac
    fi
    $DOCKER stop -t 60 "$tak" > /dev/null || { err "$tak did not stop."; return 1; }
    stop_db "$db" || warn "PostgreSQL in $db was not shut down cleanly."
    $DOCKER rename "$tak" "undone-$tak" && $DOCKER rename "$db" "undone-$db" \
        && $DOCKER rename "$old_tak" "$back_tak" && $DOCKER rename "$old_db" "$back_db" \
        || { err "Could not rename the containers. Look at: docker ps -a"; return 1; }
    start_old "$back_tak" "$back_db" || return 1
    log "$back_tak is running again. The newer version is kept, stopped, as undone-$tak and undone-$db."
}

main() {
    local ZIP="" CONTAINER="" ROLLBACK=false IGNORE_CONFIG=false DOCKER
    REHEARSE=false ASSUME_YES=false FRESH=false
    while [ $# -gt 0 ]; do
        case "$1" in
            --fresh) FRESH=true ;;
            --rehearse) REHEARSE=true ;;
            --rollback) ROLLBACK=true ;;
            --yes|-y) ASSUME_YES=true ;;
            --ignore-config) IGNORE_CONFIG=true ;;
            --container) CONTAINER="${2:-}"; [ $# -lt 2 ] || shift ;;
            -h|--help) sed -n '3,/^#====/p' "$0" | sed '$d; s/^# \{0,1\}//'; return 0 ;;
            -*) err "Unknown option: $1 (see --help)"; return 2 ;;
            *) [ -z "$ZIP" ] || { err "Name one ZIP only."; return 2; }; ZIP="$1" ;;
        esac
        shift
    done
    command -v docker &>/dev/null || { err "Docker is not installed on this machine. Run this on the machine that runs TAK Server."; return 1; }
    if docker info &>/dev/null; then DOCKER="docker"; else DOCKER="sudo docker"; fi

    # --- the install that runs now
    if [ -z "$CONTAINER" ]; then
        local names
        names=$($DOCKER ps -a --format '{{.Names}}' | grep -E '^takserver-[0-9]' || true)
        case "$(printf '%s' "$names" | grep -c .)" in
            0) err "No TAK Server container found (a name like takserver-5.8-RELEASE-75). For a new install use tak-docker-install.sh."; return 1 ;;
            1) CONTAINER="$names" ;;
            *) err "More than one TAK Server container: $(echo "$names" | tr '\n' ' ')"; echo "  Run again with --container NAME." >&2; return 1 ;;
        esac
    fi
    TAK="$CONTAINER" DB="takserver-db-${CONTAINER#takserver-}"
    if ! running "$TAK" || ! running "$DB"; then
        err "$TAK and $DB must both be running. Start them first: $SCRIPT_DIR/tak-docker-start.sh"
        return 1
    fi
    if [ "$ROLLBACK" = true ]; then roll_back "$TAK" "$DB"; return $?; fi

    [ -n "$ZIP" ] || { err "Name the new TAK Server ZIP (takserver-docker-hardened-<version>.zip from tak.gov). See --help."; return 2; }
    [ -f "$ZIP" ] || { err "ZIP not found: $ZIP"; return 1; }
    case "$(basename "$ZIP")" in
        takserver-docker-*.zip) ;;
        *) err "$(basename "$ZIP") is not a TAK Server Docker ZIP (expected takserver-docker-*.zip; the fedhub ZIP is another product)."; return 1 ;;
    esac
    ZIP=$(readlink -f "$ZIP")
    command -v unzip &>/dev/null || { err "unzip is not installed."; return 1; }
    load_installer_blocks || return 1
    if [ -n "$($DOCKER inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$DB" 2>/dev/null)" ]; then
        err "$DB was made by Docker Compose. This script does not change Compose installs: Compose would put the old container back."
        return 1
    fi

    # --- old and new version
    local OLD_TAK_DIR TOP VERSION
    OLD_TAK_DIR=$($DOCKER inspect -f '{{range .Mounts}}{{if eq .Destination "/opt/tak"}}{{.Source}}{{end}}{{end}}' "$TAK")
    [ -n "$OLD_TAK_DIR" ] || { err "$TAK has no folder mounted at /opt/tak, so this is not an install made by tak-docker-install.sh."; return 1; }
    OLD_VERSION=$($DOCKER exec "$TAK" cat /opt/tak/version.txt | tr -d '[:space:]')
    TOP=$(unzip -Z1 "$ZIP" 2>/dev/null | head -1 | cut -d/ -f1)
    VERSION=$(unzip -p "$ZIP" "$TOP/tak/version.txt" 2>/dev/null | tr -d '[:space:]')
    if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+[A-Za-z0-9._-]*$ ]] || ! [[ "$TOP" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        err "Could not read a version from $(basename "$ZIP") (looked for <folder>/tak/version.txt). Is the download complete?"
        return 1
    fi
    log "Running now: TAK Server ${OLD_VERSION} ($TAK)"
    log "New version: TAK Server ${VERSION}"
    if ! version_lt "$OLD_VERSION" "$VERSION"; then
        err "${VERSION} is not newer than ${OLD_VERSION}. Nothing was changed."
        return 1
    fi

    # --- folders and names. A rehearsal has its own, so it never meets the real ones.
    local INSTALL_DIR DATA_NAME
    INSTALL_DIR=$(dirname "$(dirname "$OLD_TAK_DIR")")
    STAMP=$(date +%Y%m%d-%H%M%S) STAGE=running RESULT=""
    OLD_TAK="old-$TAK" OLD_DB="old-$DB" DATA_NAME="tak-db-data-$VERSION"
    if [ ! -w "$INSTALL_DIR" ] || [ ! -x "$INSTALL_DIR" ]; then
        log "You cannot write to ${INSTALL_DIR} (the old install), so the new version goes in ${HOME}/tak-docker."
        INSTALL_DIR="${HOME}/tak-docker"
        mkdir -p "$INSTALL_DIR" && [ -w "$INSTALL_DIR" ] || { err "Could not make ${INSTALL_DIR}. Nothing was changed."; return 1; }
    fi
    if [ "$REHEARSE" = true ]; then
        BASE_DIR="$INSTALL_DIR/tak-upgrade-rehearsal" NEW_TAK="rehearsal-takserver-$VERSION" NEW_DB="rehearsal-takserver-db-$VERSION" NET="tak-upgrade-rehearsal"
        mkdir -p "$BASE_DIR" || return 1
    else
        BASE_DIR="$INSTALL_DIR" NEW_TAK="takserver-$VERSION" NEW_DB="takserver-db-$VERSION"
        NET=$(networks_of "$DB" | head -1)
    fi
    NEW_TAK_DIR="$BASE_DIR/$TOP/tak"
    local NEW_DATA="$BASE_DIR/$DATA_NAME" c
    for c in "$NEW_TAK" "$NEW_DB" "$OLD_TAK" "$OLD_DB"; do
        if exists "$c"; then
            err "A container named $c already exists, so this upgrade cannot use that name. Remove it (docker rm $c) or rename it, then run this again."
            return 1
        fi
    done
    if [ "$BASE_DIR/$TOP" = "$(dirname "$OLD_TAK_DIR")" ]; then err "The ZIP unpacks to the folder of the running install."; return 1; fi
    if [ ! -f "$BASE_DIR/$TOP/$MARK" ] && { [ -e "$BASE_DIR/$TOP" ] || [ -e "$NEW_DATA" ]; }; then
        err "$BASE_DIR/$TOP or $NEW_DATA already exists and was not left by an unfinished upgrade. Move it away, then run this again."
        return 1
    fi

    # --- room on the disk: the unpacked bundle, the backup and the copy of the database
    local DB_KB FREE_KB NEED_KB
    DB_KB=$(sql "$DB" "select (sum(pg_database_size(oid)) / 1024)::bigint from pg_database" | tr -d '[:space:]')
    [[ "$DB_KB" =~ ^[0-9]+$ ]] || { err "The database does not answer. Look at: docker logs $DB"; return 1; }
    FREE_KB=$(df -Pk "$BASE_DIR" | awk 'NR == 2 { print $4 }')
    NEED_KB=$((DB_KB * 3 + 4 * 1024 * 1024))
    if [ "$FREE_KB" -lt "$NEED_KB" ]; then
        err "Not enough free space in ${BASE_DIR}: $((FREE_KB / 1048576)) GB free, $((NEED_KB / 1048576 + 1)) GB needed (Docker needs about 5 GB more for the images)."
        return 1
    fi

    # --- 1. unzip and build. TAK Server keeps running.
    HELPER_IMAGE=$($DOCKER inspect -f '{{.Image}}' "$TAK")
    local OLD_IMAGE="$HELPER_IMAGE" DB_DOCKERFILE="" TAK_DOCKERFILE="" ARCH="" df
    if [ -e "$BASE_DIR/$TOP" ]; then
        log "Removing what an unfinished upgrade left: $BASE_DIR/$TOP"
        remove_dir "$BASE_DIR" "$DATA_NAME" && remove_dir "$BASE_DIR" "$TOP" || return 1
    fi
    log "Unpacking $(basename "$ZIP") ..."
    mkdir "$BASE_DIR/$TOP" && touch "$BASE_DIR/$TOP/$MARK" && unzip -q -o "$ZIP" -d "$BASE_DIR" || { err "Could not unpack the ZIP. Nothing was changed."; return 1; }
    cd "$BASE_DIR/$TOP" || return 1
    # As in the installer: the scripts need the execute bit, and the containers' users write through group 0.
    find tak -type f -name '*.sh' -exec chmod +x {} +
    root_sh "$HELPER_IMAGE" 'chgrp -R 0 /new && chmod -R g+rwX /new' -v "$NEW_TAK_DIR":/new || return 1
    if wal_conf_patch "tak/db-utils/postgresql.conf" "."; then log "Database config: WAL archiving into a missing folder switched off (as the installer does)"; fi

    select_db_dockerfile || return 1
    for df in docker/Dockerfile.takserver-arm docker/Dockerfile.takserver.arm64 docker/Dockerfile.hardened-takserver docker/Dockerfile.takserver; do
        case "$ARCH:$df" in arm64:*|aarch64:*) ;; *arm*) continue ;; esac
        if [ -f "$df" ]; then TAK_DOCKERFILE="$df"; break; fi
    done
    [ -n "$TAK_DOCKERFILE" ] || { err "No TAK Server Dockerfile found in the ZIP. Nothing was changed."; return 1; }
    if ! $DOCKER buildx version &>/dev/null && grep -Eq '^[[:space:]]*ARG[[:space:]]+TARGETARCH' "$DB_DOCKERFILE"; then
        err "This bundle needs Docker BuildKit (docker buildx). Ubuntu/Debian: sudo apt-get install docker-buildx"
        return 1
    fi
    # Images built from the same ZIP in the last 7 days (by a rehearsal, a failed try, or an upgrade that was rolled back) are used again.
    local RECORD="$INSTALL_DIR/.tak-upgrade-images-$VERSION" ZIP_SUM IDS
    image_ids() { $DOCKER image inspect -f '{{.Id}}' "takserver-db:$VERSION" "takserver:$VERSION" 2>/dev/null | tr '\n' ' '; }
    ZIP_SUM=$(sha256sum "$ZIP" | cut -d' ' -f1)
    IDS=$(image_ids)
    if [ -n "$IDS" ] && [ -n "$(find "$RECORD" -mtime -7 2>/dev/null)" ] && [ "$(cat "$RECORD")" = "$ZIP_SUM $IDS" ]; then
        log "Using the images built earlier from this ZIP."
    else
        log "Building the database image (several minutes). TAK Server keeps running."
        patch_db_dockerfile
        $DOCKER build --pull --no-cache -t "takserver-db:$VERSION" -f "$DB_DOCKERFILE" . \
            || { err "The database image did not build. Nothing was changed; TAK Server ${OLD_VERSION} is still running. If a download failed (see above), run this again."; return 1; }
        log "Building the TAK Server image ..."
        build_app_image "$TAK_DOCKERFILE" \
            || { err "The TAK Server image did not build. Nothing was changed; TAK Server ${OLD_VERSION} is still running. If a download failed (see above), run this again."; return 1; }
        echo "$ZIP_SUM $(image_ids)" > "$RECORD"
    fi

    # --- 2. look at the new images and decide how the data gets there
    local NEW_PGDATA NEW_UID NEW_PG OLD_PG DATA_DIR WANT_SCHEMA DATA_SRC="" DATA_DEST="" HOW=load type name src dest
    NEW_PGDATA=$($DOCKER image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "takserver-db:$VERSION" | sed -n 's/^PGDATA=//p')
    NEW_UID=$($DOCKER run --rm --network none --entrypoint id "takserver-db:$VERSION" -u 2>/dev/null | tr -d '[:space:]')
    NEW_PG=$($DOCKER run --rm --network none --entrypoint cat "takserver-db:$VERSION" "${NEW_PGDATA:-/nowhere}/PG_VERSION" 2>/dev/null | tr -d '[:space:]')
    if [ -z "$NEW_PG" ] || ! [[ "$NEW_UID" =~ ^[1-9][0-9]*$ ]]; then
        err "The new database image is not laid out like the hardened ones (a PostgreSQL folder in PGDATA and a user that is not root)."
        echo "  This script cannot keep the data of such an image outside its container. Use the takserver-docker-hardened ZIP. Nothing was changed." >&2
        return 1
    fi
    WANT_SCHEMA=$(jar_schema tak/db-utils/SchemaManager.jar)
    local OLD_SCHEMA; OLD_SCHEMA=$(schema_of "$DB")
    if ! [[ "$WANT_SCHEMA" =~ ^[0-9]+$ ]] || ! [[ "$OLD_SCHEMA" =~ ^[0-9]+$ ]] || [ "$WANT_SCHEMA" -lt "$OLD_SCHEMA" ]; then
        err "Could not match the database schema (${OLD_SCHEMA:-?} now) with the new version's SchemaManager.jar (${WANT_SCHEMA:-?}). Nothing was changed."
        return 1
    fi
    OLD_PG=$(sql "$DB" 'show server_version_num' | tr -d '[:space:]'); OLD_PG=$((${OLD_PG:-0} / 10000))
    if [ "$NEW_PG" -lt "$OLD_PG" ]; then err "The new version has an older PostgreSQL (${NEW_PG}) than the running one (${OLD_PG}). Nothing was changed."; return 1; fi
    DATA_DIR=$(sql "$DB" 'show data_directory' | tr -d '[:space:]')
    while IFS='|' read -r type name src dest; do
        case "$DATA_DIR" in
            "$dest"|"$dest"/*) if [ "${#dest}" -gt "${#DATA_DEST}" ]; then DATA_DEST="$dest"; DATA_SRC="$src"; [ "$type" != volume ] || DATA_SRC="$name"; fi ;;
        esac
    done < <($DOCKER inspect -f '{{range .Mounts}}{{.Type}}|{{.Name}}|{{.Source}}|{{.Destination}}{{println}}{{end}}' "$DB" | grep .)
    # The files can be copied when it is the same PostgreSQL major version at the same place with nothing outside the folder. Anything else is
    # loaded from the backup. A rehearsal always loads: the files of a running database cannot be copied.
    if [ "$REHEARSE" = false ] && [ "${UPGRADE_LOAD:-}" != 1 ] && [ "$NEW_PG" = "$OLD_PG" ] && [ -n "$DATA_SRC" ] && [ "$DATA_DIR" = "$NEW_PGDATA" ] \
        && [ "$(sql "$DB" "select count(*) from pg_tablespace where spcname not in ('pg_default', 'pg_global')" | tr -d '[:space:]')" = "0" ]; then
        HOW=copy
    fi
    [ "$FRESH" = false ] || HOW=fresh
    log "PostgreSQL ${OLD_PG} to ${NEW_PG}, database schema ${OLD_SCHEMA} to ${WANT_SCHEMA}"
    case "$HOW" in
        copy)  log "The new database is made by copying the files of the old one" ;;
        load)  log "The new database is made by loading a backup of the old one" ;;
        fresh) warn "--fresh: the new database starts EMPTY. Messages, missions and data packages stay in the old version and the backup."
               # TAK Server keeps the list of revoked certificates it issued in the database
               c=$(sql "$DB" 'select count(revocation_date) from certificate' | tr -d '[:space:]')
               [ "${c:-0}" = "0" ] || warn "${c} certificate(s) were revoked on this server. An empty database does not know that: revoke them again, or upgrade without --fresh." ;;
    esac

    # --- would the new version accept the settings? Only an error that the old version's own schema file does not give counts.
    local XML_OLD XML_NEW
    xml_check() { root_sh "takserver:$VERSION" 'command -v xmllint > /dev/null || exit 0; xmllint --noout --schema /xsd/CoreConfig.xsd /old/CoreConfig.xml 2>&1 | grep -E "error" | sed "s/^[^:]*:[0-9]*: //"; true' -v "$1":/xsd:ro -v "$OLD_TAK_DIR":/old:ro; }
    XML_OLD=$(xml_check "$OLD_TAK_DIR") && XML_NEW=$(xml_check "$NEW_TAK_DIR") || { err "Could not check CoreConfig.xml. Nothing was changed."; return 1; }
    [ -z "$XML_OLD" ] || XML_NEW=$(printf '%s\n' "$XML_NEW" | grep -vxF -- "$XML_OLD" || true)
    if [ -n "$XML_NEW" ]; then
        warn "TAK Server ${VERSION} does not accept something in your CoreConfig.xml:"
        printf '%s\n' "$XML_NEW" | sed 's/^/      /'
        if [ "$IGNORE_CONFIG" != true ]; then
            err "Nothing was changed. Correct $OLD_TAK_DIR/CoreConfig.xml, or run again with --ignore-config."
            return 1
        fi
    else
        log "CoreConfig.xml fits the new version"
    fi
    local CARRIED
    CARRIED=$(carry_over "$OLD_IMAGE" "$OLD_TAK_DIR" "$NEW_TAK_DIR" 1) || { err "Could not read the old settings. Nothing was changed."; return 1; }
    if [ -n "$CARRIED" ]; then
        echo "  Besides certificates, users and CoreConfig.xml, these files were added or changed on this server:"
        printf '%s\n' "$CARRIED" | sed -n 's/^copied /      will be copied:     /p; s/^not-copied /      will NOT be copied: /p'
        case "$CARRIED" in *lib/*.jar*) warn "Plugins in lib/ are made for one TAK Server version. Check that yours work with ${VERSION}." ;; esac
        case "$CARRIED" in *not-copied*) warn "The new version brings its own copy of the files that are not copied. Make your changes there again: $NEW_TAK_DIR" ;; esac
    fi
    # What the old server shows on its ports, to compare with the new one
    local PORT CERTS="" OLD_API
    for PORT in 8089 8443 8446; do
        c=$(port_cert "$TAK" "$PORT"); [ -z "$c" ] || CERTS+="$PORT $c"$'\n'
    done
    OLD_API=$(api_version "$TAK")
    [ -n "$CERTS" ] || { err "TAK Server ${OLD_VERSION} answers on none of 8089, 8443 and 8446. Repair it before you upgrade. Nothing was changed."; return 1; }

    # --- 3. ask, stop, back up
    if [ "$REHEARSE" = false ]; then
        echo ""
        echo "  Ready. TAK Server now stops for a few minutes (longer with a big database). Clients reconnect on their own."
        echo "  The old version is kept as it is. If the new one does not pass its checks, the old one is started again."
        if [ "$ASSUME_YES" != true ]; then
            local answer=""
            read -r -p "  Stop TAK Server ${OLD_VERSION} and upgrade to ${VERSION} now? [y/N] " answer || true
            case "$answer" in y|Y|yes|YES) ;; *) echo "  Nothing was changed. The new images are kept for the next try."; return 1 ;; esac
        fi
        trap 'echo; err "Interrupted."; undo; exit 130' INT TERM
        STAGE="tak-stopped"
        log "Stopping TAK Server ${OLD_VERSION} ..."
        $DOCKER stop -t 60 "$TAK" > /dev/null || { fail "TAK Server did not stop."; return 1; }
    else
        trap 'echo; err "Interrupted."; undo; exit 130' INT TERM
    fi
    local BACKUP="$BASE_DIR/tak-db-backup-$OLD_VERSION-$STAMP.sql" BEFORE AFTER
    log "Writing a database backup: $BACKUP"
    BEFORE=$(table_rows "$DB")
    if ! ( umask 077; $DOCKER exec -u postgres "$DB" pg_dumpall > "$BACKUP" ) || ! tail -n 5 "$BACKUP" | grep -q 'PostgreSQL database cluster dump complete'; then
        rm -f "$BACKUP"
        fail "The backup did not finish (disk full?)."; return 1
    fi
    [ -n "$BEFORE" ] || { fail "Could not count the rows of the database."; return 1; }

    # --- 4. settings, certificates and the database for the new version
    if [ "$REHEARSE" = false ]; then
        stop_db "$DB" must || { fail "PostgreSQL did not shut down cleanly, so its files cannot be copied."; return 1; }
        $DOCKER rename "$TAK" "$OLD_TAK" && $DOCKER rename "$DB" "$OLD_DB" || { fail "Could not rename the old containers."; return 1; }
    else
        OLD_TAK="$TAK" OLD_DB="$DB"
        $DOCKER network rm "$NET" > /dev/null 2>&1
        # --internal: the copy reaches nothing outside (no federation, LDAP or feeds from a second server with the same identity)
        $DOCKER network create --internal "$NET" > /dev/null || { err "Could not make the rehearsal network."; return 1; }
    fi
    STAGE=old-renamed
    carry_over "$OLD_IMAGE" "$OLD_TAK_DIR" "$NEW_TAK_DIR" > /dev/null || { fail "Could not copy the settings and certificates."; return 1; }
    mkdir "$NEW_DATA" || { fail "Could not make $NEW_DATA."; return 1; }
    if [ "$HOW" = copy ]; then
        log "Copying the database files ..."
        root_sh "takserver-db:$VERSION" 'cp -a "/src$SUB/." /dst/ && rm -f /dst/postmaster.pid && chown -R "$ID:0" /dst && chmod 700 /dst' \
            -e SUB="${DATA_DIR#"$DATA_DEST"}" -e ID="$NEW_UID" -v "$DATA_SRC":/src:ro -v "$NEW_DATA":/dst || { fail "Could not copy the database files."; return 1; }
    else
        root_sh "takserver-db:$VERSION" 'cp -a "$FROM/." /dst/ && chown "$ID:0" /dst && chmod 700 /dst' \
            -e FROM="$NEW_PGDATA" -e ID="$NEW_UID" -v "$NEW_DATA":/dst || { fail "Could not make the new database folder."; return 1; }
    fi

    copy_run_args "$OLD_DB" "${DATA_DEST:-$NEW_PGDATA}"
    $DOCKER create "${RUN_ARGS[@]}" -v "$NEW_DATA:$NEW_PGDATA:z" -v "$NEW_TAK_DIR:/opt/tak:z" --network "$NET" --network-alias tak-database \
        --name "$NEW_DB" "takserver-db:$VERSION" > /dev/null && { [ "$REHEARSE" = true ] || join_other_networks "$OLD_DB" "$NEW_DB"; } \
        && $DOCKER start "$NEW_DB" > /dev/null || { fail "The new database container did not start."; return 1; }
    if [ "$HOW" != copy ]; then
        log "Setting up the new database ..."
        wait_until 600 fresh_db_ready "$NEW_DB" "$WANT_SCHEMA" || { fail "The new database was not ready after 10 minutes."; return 1; }
    fi
    if [ "$HOW" = load ]; then
        # TAK's start script has set up an empty database with its own settings. Its empty "cot" makes room for the one in the backup.
        log "Loading the backup ..."
        sql "$NEW_DB" 'drop database cot with (force)' postgres > /dev/null || { fail "Could not make room for the backup."; return 1; }
        # "role already exists" is expected, so errors do not stop it; the row counts below tell whether everything arrived.
        $DOCKER exec -i -u postgres "$NEW_DB" psql -X -q -d postgres < "$BACKUP" > "$BASE_DIR/$TOP/load.log" 2>&1
        sql "$NEW_DB" 'analyze' > /dev/null
    fi
    wait_until 300 db_answers "$NEW_DB" || { fail "The new database does not answer."; return 1; }
    log "Upgrading the database schema ..."
    upgrade_schema "$NEW_DB" "$WANT_SCHEMA" || { fail "The database could not be upgraded."; return 1; }
    AFTER=$(table_rows "$NEW_DB")
    [ "$HOW" = fresh ] || compare_rows "$BEFORE" "$AFTER" || { fail "Rows are missing in the upgraded database."; return 1; }
    log "Database: $(printf '%s\n' "$BEFORE" | awk '{ n += $2 } END { print n }') rows in $(printf '%s\n' "$BEFORE" | grep -c .) tables before, $(printf '%s\n' "$AFTER" | awk '{ n += $2 } END { print n }') rows in $(printf '%s\n' "$AFTER" | grep -c .) tables after"

    # --- 5. the new TAK Server
    copy_run_args "$OLD_TAK" /opt/tak
    local TAK_NET="$NET"
    [ "$REHEARSE" = true ] || TAK_NET=$(networks_of "$OLD_TAK" | head -1)
    $DOCKER create -it "${RUN_ARGS[@]}" -v "$NEW_TAK_DIR:/opt/tak:z" --network "$TAK_NET" --label "tak-upgrade.old-tak=$OLD_TAK" --label "tak-upgrade.old-db=$OLD_DB" \
        --name "$NEW_TAK" "takserver:$VERSION" > /dev/null && { [ "$REHEARSE" = true ] || join_other_networks "$OLD_TAK" "$NEW_TAK"; } \
        && $DOCKER start "$NEW_TAK" > /dev/null || { fail "The new TAK Server container did not start."; return 1; }
    prune_health_list "$NEW_DB" takserver-db
    prune_health_list "$NEW_TAK" takserver
    log "Waiting for TAK Server ${VERSION} (up to 10 minutes; it takes a minute or two) ..."
    wait_until 600 tak_connected "$NEW_DB" || { fail "TAK Server ${VERSION} did not connect to its database."; return 1; }
    while read -r PORT c; do
        [ -n "$PORT" ] || continue
        wait_until 300 same_cert "$NEW_TAK" "$PORT" "$c" || { fail "Port $PORT does not answer with the same certificate as before."; return 1; }
        log "Port $PORT answers with the same certificate as before"
    done <<< "$CERTS"
    if [ -n "$OLD_API" ]; then
        wait_until 300 api_is "$NEW_TAK" "$VERSION" || { fail "The admin certificate does not get version ${VERSION} from 8443 (it got: $(api_version "$NEW_TAK" | head -c 200))."; return 1; }
        log "The admin certificate works on 8443, and TAK Server says it is ${VERSION}"
    else
        warn "Not checked: signing in with the admin certificate (it did not work, or is not set, on the old version either)."
    fi
    lock_key_files "$NEW_TAK" || warn "Check the keystores: docker exec -u root $NEW_TAK ls -l /opt/tak/certs/files"

    trap - INT TERM
    RESULT=ok
    if [ "$REHEARSE" = true ]; then
        undo
        cd "$INSTALL_DIR" && remove_dir "$INSTALL_DIR" "$(basename "$BASE_DIR")"
        echo ""
        log "The rehearsal worked: a copy of this server runs on TAK Server ${VERSION}. The copy is deleted and TAK Server ${OLD_VERSION} was not touched."
        echo "  Now upgrade (the images are ready, so it starts sooner):  $0 $([ "$FRESH" = false ] || echo '--fresh ')$ZIP"
        return 0
    fi
    rm -f "$BASE_DIR/$TOP/$MARK"
    echo ""
    log "Done. TAK Server ${VERSION} is running (it was ${OLD_VERSION})."
    echo "  Files now:       $NEW_TAK_DIR   (certificates: certs/files)"
    echo "  Database now:    $NEW_DATA"
    echo "  Backup:          $BACKUP"
    echo "  Old version:     $OLD_TAK and $OLD_DB (stopped), files in $(dirname "$OLD_TAK_DIR"), database in ${DATA_SRC:-its container}"
    echo "  Go back:         $0 --rollback"
    echo "  Anything of yours that uses the old folder (backup jobs, certificate renewal) must now use the new one."
    echo "  When you are happy (a few days), free the space:  docker rm $OLD_TAK $OLD_DB   and then delete the old folders."
    return 0
}

# Runs main only when the script is started, not when the CI check sources it for its functions.
# No "set -e": a failed step must put the old version back, not end the script where it stands.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
    exit $?
fi

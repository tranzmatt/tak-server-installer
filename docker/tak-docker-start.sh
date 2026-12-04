#!/bin/bash
#==========================================================================
# Start a TAK Server Docker install in the right order, and wait until it works.
#
# Why: "docker start takserver-db-<VERSION> takserver-<VERSION>" starts both containers at once and does not wait for anything.
# TAK Server then starts while PostgreSQL is still coming up (or still running crash recovery after an unclean stop). This script
# starts the database, waits until PostgreSQL answers a query, then starts TAK Server and waits until it holds a connection to the
# database and answers on 8089 and 8443 on this machine.
#
# Run it on the machine that runs the containers, from a copy of this repo:   ./docker/tak-docker-start.sh
#   --container NAME   the TAK Server container (only needed when there is more than one)
#
# Stop the install with ./docker/tak-docker-stop.sh (a plain docker stop kills PostgreSQL). The containers have no restart policy,
# so after a reboot run this script again.
#==========================================================================

RED='\033[0;31m'
GRN='\033[0;32m'
YEL='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GRN}[+]${NC} $1"; }
warn() { echo -e "${YEL}[!]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1" >&2; }

POLL="${START_POLL_SECONDS:-5}"
PORTS="${START_PORTS:-8089 8443}"

# Calls $1 (a function name, with the rest as its arguments) every $POLL seconds until it succeeds or $2 seconds have passed.
wait_until() {
    local max="$1" waited=0; shift
    while [ "$waited" -lt "$max" ]; do
        "$@" && return 0
        sleep "$POLL"
        waited=$((waited + POLL))
        [ "$POLL" -eq 0 ] && waited=$((waited + 1))
    done
    return 1
}

db_answers() {          # PostgreSQL in container $1 answers a query on the cot database
    [ "$($DOCKER exec -u postgres "$1" psql -d cot -tAc 'select 1' 2>/dev/null | tr -d '[:space:]')" = "1" ]
}
tak_connected() {       # TAK Server holds at least one connection ("martiuser") to the database in container $1
    local n
    n=$($DOCKER exec -u postgres "$1" psql -d cot -tAc "select count(*) from pg_stat_activity where usename = 'martiuser'" 2>/dev/null | tr -d '[:space:]')
    [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt 0 ]
}
ports_open() {          # every port in $PORTS takes a TCP connection on this machine
    local p
    for p in $PORTS; do
        timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$p" 2>/dev/null || return 1
    done
}
running() { [ "$($DOCKER inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]; }

main() {
    local CONTAINER="" DOCKER
    while [ $# -gt 0 ]; do
        case "$1" in
            --container) CONTAINER="${2:-}"; shift ;;
            -h|--help) sed -n 2,15p "$0"; return 0 ;;
            *) err "Unknown option: $1 (see --help)"; return 2 ;;
        esac
        shift
    done

    command -v docker &>/dev/null || { err "Docker is not installed on this machine. Run this on the machine that runs TAK Server."; return 1; }
    if docker info &>/dev/null; then DOCKER="docker"; else DOCKER="sudo docker"; fi

    # --- find the TAK Server container and its database container (same naming as the installer and tak-docker-stop.sh)
    if [ -z "$CONTAINER" ]; then
        local names count
        names=$($DOCKER ps -a --format '{{.Names}}' | grep -E '^takserver-[0-9]' || true)
        count=$(printf '%s' "$names" | grep -c . || true)
        if [ "$count" -eq 0 ]; then
            err "No TAK Server container found (a name like takserver-5.8-RELEASE-75). Is this the machine that runs it?"
            return 1
        elif [ "$count" -gt 1 ]; then
            err "More than one TAK Server container: $(echo "$names" | tr '\n' ' ')"
            echo "  Run again with --container NAME for the one to start." >&2
            return 1
        fi
        CONTAINER="$names"
    fi
    local TAK="$CONTAINER" VERSION DB
    VERSION="${TAK#takserver-}"
    DB="takserver-db-${VERSION}"
    if ! $DOCKER inspect "$TAK" > /dev/null 2>&1; then
        err "The TAK Server container $TAK does not exist."
        return 1
    fi
    if ! $DOCKER inspect "$DB" > /dev/null 2>&1; then
        err "The database container $DB does not exist. Is $TAK a TAK Server container made by the installer?"
        return 1
    fi

    # --- 1. the database first
    local db_was_down=false
    if running "$DB"; then
        log "The database container ($DB) is already running."
    else
        db_was_down=true
        log "Starting the database container ($DB) ..."
        $DOCKER start "$DB" > /dev/null || { err "The database container did not start. Look at: docker logs $DB"; return 1; }
    fi
    log "Waiting for PostgreSQL to answer (up to 3 minutes; longer after an unclean stop, while it recovers) ..."
    if ! wait_until 180 db_answers "$DB"; then
        err "PostgreSQL did not answer within 3 minutes. TAK Server was not started. Look at: docker logs $DB"
        return 1
    fi
    log "PostgreSQL is up."

    # --- 2. then TAK Server. One left running while its database was down is restarted, so it opens fresh connections.
    if running "$TAK"; then
        if [ "$db_was_down" = true ]; then
            log "TAK Server ($TAK) was running without its database. Restarting it ..."
            $DOCKER restart -t 60 "$TAK" > /dev/null || { err "TAK Server did not restart. Look at: docker logs $TAK"; return 1; }
        else
            log "TAK Server ($TAK) is already running."
        fi
    else
        log "Starting TAK Server ($TAK) ..."
        $DOCKER start "$TAK" > /dev/null || { err "TAK Server did not start. Look at: docker logs $TAK"; return 1; }
    fi

    log "Waiting for TAK Server to connect to the database (up to 5 minutes; it takes a minute or two) ..."
    if ! wait_until 300 tak_connected "$DB"; then
        err "TAK Server has not connected to the database after 5 minutes. Look at: docker logs $TAK"
        return 1
    fi
    log "Waiting for TAK Server to answer on ports $PORTS ..."
    if ! wait_until 120 ports_open; then
        err "TAK Server is connected to the database but does not answer on all of ports $PORTS. Look at: docker logs $TAK"
        return 1
    fi
    log "TAK Server is up: connected to its database and answering on ports $PORTS."
    echo ""
    echo "  Stop it with:   $(dirname "$0")/tak-docker-stop.sh"
    return 0
}

# Runs main only when the script is started, not when the CI check sources it for its functions.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
    exit $?
fi

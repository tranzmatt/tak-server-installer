#!/usr/bin/env bash
# Starts TAKX with the Auto Configure plugin told which TAK server and gpsd to use.
set -euo pipefail

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--takx DIR] [--server PACKAGE.zip] [--gpsd HOST[:PORT]] [-- TAKX args...]

  --takx DIR      TAKX install. Default: /opt/TAKX-CIV, else /opt/TAKX
  --server ZIP    TAK certificate enrollment package. Asks for your TAK username and
                  password; press Enter at the username if the server is already set up.
  --gpsd H[:P]    Take this device's position from that gpsd.
USAGE
}

takx=
server=
while [ $# -gt 0 ]; do
  case "$1" in
    --takx)   takx=${2:?--takx needs a folder}; shift 2 ;;
    --server) server=${2:?--server needs a zip}; shift 2 ;;
    --gpsd)   export TAKX_AUTOCONFIG_GPSD=${2:?--gpsd needs host[:port]}; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    *) usage >&2; exit 1 ;;
  esac
done

if [ -z "$takx" ]; then
  opt=${TAKX_OPT:-/opt}    # for the test
  for takx in "$opt/TAKX-CIV" "$opt/TAKX"; do
    [ -x "$takx/TAKXConsole" ] && break
  done
  [ -x "$takx/TAKXConsole" ] || { echo "no TAKX in $opt/TAKX-CIV or $opt/TAKX; name it with --takx" >&2; exit 1; }
  echo "Using TAKX in $takx" >&2
fi

[ -x "$takx/TAKXConsole" ] || { echo "no TAKXConsole in $takx" >&2; exit 1; }

if [ -n "$server" ]; then
  [ -f "$server" ] || { echo "package not found: $server" >&2; exit 1; }
  TAKX_AUTOCONFIG_SERVER=$(readlink -f "$server")
  export TAKX_AUTOCONFIG_SERVER
  unset TAKX_AUTOCONFIG_USER TAKX_AUTOCONFIG_PASSWORD
  user=
  password=
  read -r -p "TAK username (Enter to skip): " user || true
  if [ -n "$user" ]; then
    IFS= read -r -s -p "TAK password: " password || true
    echo >&2
    export TAKX_AUTOCONFIG_USER=$user TAKX_AUTOCONFIG_PASSWORD=$password
  fi
fi

exec "$takx/TAKXConsole" "$@"

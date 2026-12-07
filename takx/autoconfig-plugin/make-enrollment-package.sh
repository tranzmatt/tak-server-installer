#!/usr/bin/env bash
# Makes a TAK certificate-enrollment data package for takx-launch.sh --server, ATAK and the like.
set -euo pipefail

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--name NAME] [--address HOST] [--port PORT] [--ca TRUSTSTORE.p12]
       [--out FILE.zip] [--force]

  --name NAME     Name of the connection, as the client shows it.
  --address HOST  The server's IP address or DNS name, without a port.
  --port PORT     Streaming port. Default: 8089
  --ca FILE       The server's truststore (.p12). Never a file with a private key.
  --out FILE      Default: the name, in ../configs if there is one.
  --force         Replace an existing file without asking.

Leave out --name, --address or --ca and you are asked for what is missing.
The truststore password is TAK_CA_PASSWORD if set, else TAK's default, else you are asked.
USAGE
}

die() { echo "$*" >&2; exit 1; }

here=$(cd "$(dirname "$0")" && pwd)
configs=$here/../configs
name='' address='' port='' ca='' out='' force=
while [ $# -gt 0 ]; do
  case "$1" in
    --name)    name=${2:?--name needs a value}; shift 2 ;;
    --address) address=${2:?--address needs a value}; shift 2 ;;
    --port)    port=${2:?--port needs a value}; shift 2 ;;
    --ca)      ca=${2:?--ca needs a file}; shift 2 ;;
    --out)     out=${2:?--out needs a file}; shift 2 ;;
    --force)   force=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 1 ;;
  esac
done

# ask VARIABLE QUESTION [DEFAULT]
ask() {
  local answer=
  read -r -p "$2${3:+ [$3]}? " answer || true
  # read shows its prompt only on a terminal
  [ -t 0 ] || echo "$2${3:+ [$3]}? " >&2
  printf -v "$1" '%s' "${answer:-${3-}}"
}

slug() {
  local s
  s=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-')
  s=${s#-}
  s=${s%-}
  printf '%s' "${s:-server}"
}

default_out() {
  if [ -d "$configs" ]; then
    printf '%s/%s.zip' "$(cd "$configs" && pwd)" "$(slug "$name")"
  else
    printf '%s.zip' "$(slug "$name")"
  fi
}

asking=
if [ -z "$name" ] || [ -z "$address" ] || [ -z "$ca" ]; then asking=1; fi

[ -n "$name" ] || ask name "Connection name"
[ -n "$name" ] || die "--name is required"
[ -n "$address" ] || ask address "Server address (IP or DNS name)"
[ -n "$address" ] || die "--address is required"
[[ $address =~ ^[A-Za-z0-9._-]+$ ]] || die "not an IP address or DNS name (give the port with --port): $address"
if [ -z "$port" ]; then
  if [ -n "$asking" ]; then ask port "Streaming port" 8089; else port=8089; fi
fi
[[ $port =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || die "bad port: $port"
if [ -z "$ca" ]; then
  found=("$configs"/truststore*.p12)
  default=
  if [ "${#found[@]}" -eq 1 ] && [ -f "${found[0]}" ]; then default=$(readlink -f "${found[0]}"); fi
  ask ca "Server truststore (.p12)" "$default"
fi
[ -n "$ca" ] || die "--ca is required"
[ -f "$ca" ] || die "truststore not found: $ca"

# The password goes to openssl in the environment, never on a command line.
export P12_PASSWORD=${TAK_CA_PASSWORD-atakatak}
legacy=()
opens() {
  if openssl pkcs12 -in "$ca" -passin env:P12_PASSWORD -nokeys > /dev/null 2>&1; then legacy=(); return 0; fi
  # TAK's older .p12 files use ciphers that OpenSSL 3 keeps in its legacy provider.
  if openssl pkcs12 -legacy -in "$ca" -passin env:P12_PASSWORD -nokeys > /dev/null 2>&1; then legacy=(-legacy); return 0; fi
  return 1
}
if ! opens; then
  if [ -z "${TAK_CA_PASSWORD+x}" ]; then
    P12_PASSWORD=
    IFS= read -r -s -p "Truststore password: " P12_PASSWORD || true
    echo >&2
  fi
  opens || die "cannot open $ca with that password"
fi
if openssl pkcs12 "${legacy[@]}" -in "$ca" -passin env:P12_PASSWORD -nocerts -nodes 2>/dev/null | grep -q 'PRIVATE KEY'; then
  die "$ca holds a private key, so it is a client or admin certificate, not a truststore. Not packaged."
fi

if [ -z "$out" ]; then
  if [ -n "$asking" ]; then ask out "Write the package to" "$(default_out)"; else out=$(default_out); fi
fi
if [ -e "$out" ] && [ -z "$force" ]; then
  replace=
  ask replace "$out exists. Replace it (y/N)"
  [[ $replace == [yY]* ]] || die "left $out as it was (--force replaces it)"
fi

# Is the address one the server's certificate names? Only a warning: the package is made either way.
check_address() {
  local cert kind=-checkhost sni=(-servername "$address")
  if [[ $address =~ ^[0-9.]+$ ]]; then kind=-checkip sni=(-noservername); fi
  cert=$(timeout 5 openssl s_client -connect "$address:$port" "${sni[@]}" < /dev/null 2>/dev/null |
    openssl x509 2>/dev/null) || cert=
  if [ -z "$cert" ]; then
    echo "Could not check the server's certificate: nothing answered at $address:$port." >&2
  # Newer OpenSSL also exits with an error on a mismatch, so go by what it says.
  elif [[ $(openssl x509 -noout "$kind" "$address" <<< "$cert" || true) == *"does NOT match"* ]]; then
    echo "WARNING: $address is not named in the server's certificate. Clients may refuse to connect." >&2
  fi
}
check_address

P12_NAME=$name P12_CONNECT=$address:$port:ssl python3 -I - "$ca" "$out" <<'PY'
import os, sys, uuid, zipfile
from xml.sax.saxutils import escape, quoteattr

ca, out = sys.argv[1], sys.argv[2]
ca_name = os.path.basename(ca)
types = {int: "class java.lang.Integer", bool: "class java.lang.Boolean", str: "class java.lang.String"}


def entry(key, value):
    text = str(value).lower() if isinstance(value, bool) else str(value)
    return f'    <entry key="{key}" class="{types[type(value)]}">{escape(text)}</entry>\n'


pref = ("<?xml version='1.0' encoding='UTF-8' standalone='yes'?>\n<preferences>\n"
        '  <preference version="1" name="cot_streams">\n'
        + "".join(entry(k, v) for k, v in [
            ("count", 1),
            ("description0", os.environ["P12_NAME"]),
            ("enabled0", True),
            ("connectString0", os.environ["P12_CONNECT"]),
            # "cert/" although the zip says certs/: that is how TAK clients expect it.
            ("caLocation0", "cert/" + ca_name),
            ("caPassword0", os.environ["P12_PASSWORD"]),
            ("enrollForCertificateWithTrust0", True),
            ("useAuth0", True),
            ("cacheCreds0", "Cache credentials"),
        ])
        + '  </preference>\n  <preference version="1" name="com.atakmap.app_preferences">\n'
        + entry("displayServerConnectionWidget", True)
        + "  </preference>\n</preferences>\n")

files = ["certs/config.pref", "certs/" + ca_name]
manifest = ('<MissionPackageManifest version="2">\n  <Configuration>\n'
            f'    <Parameter name="uid" value="{uuid.uuid4()}"/>\n'
            f'    <Parameter name="name" value={quoteattr(os.path.splitext(os.path.basename(out))[0])}/>\n'
            '    <Parameter name="onReceiveDelete" value="true"/>\n'
            "  </Configuration>\n  <Contents>\n"
            + "".join(f'    <Content ignore="false" zipEntry={quoteattr(f)}/>\n' for f in files)
            + "  </Contents>\n</MissionPackageManifest>\n")

# Written beside the target and moved into place, so a failure leaves no half package.
part = out + ".part"
try:
    with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("MANIFEST/manifest.xml", manifest)
        z.writestr("certs/config.pref", pref)
        z.write(ca, "certs/" + ca_name)
    os.replace(part, out)
finally:
    if os.path.exists(part):
        os.remove(part)
PY
echo "Made $out ($name, $address:$port)"

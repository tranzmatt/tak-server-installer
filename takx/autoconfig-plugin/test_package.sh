#!/usr/bin/env bash
# Tests of make-enrollment-package.sh: what it makes is read back with the plugin's own reader.
# Certificates and passwords are made up here. Needs a JDK, openssl and python3.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
server_pid=
trap '[ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null; rm -rf "$tmp"' EXIT
unset TAK_CA_PASSWORD

# A copy in a folder of its own, so the real takx/configs does not change the defaults.
mkdir -p "$tmp/takx/autoconfig-plugin" "$tmp/takx/configs" "$tmp/work"
cp "$here/make-enrollment-package.sh" "$tmp/takx/autoconfig-plugin/" 2>/dev/null
script=$tmp/takx/autoconfig-plugin/make-enrollment-package.sh
configs=$tmp/takx/configs

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=test-ca \
  -addext "subjectAltName=IP:127.0.0.1,DNS:tak.test" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
p12() { openssl pkcs12 -export -in "$tmp/cert.pem" -passout "pass:$2" -out "$1" "${@:3}" 2>/dev/null; }
ca=$configs/truststore-Test.p12
p12 "$ca" atakatak -nokeys
other=$tmp/work/other.p12
p12 "$other" 'se cret<&"' -nokeys
p12 "$tmp/work/admin.p12" atakatak -inkey "$tmp/key.pem"
p12 "$tmp/work/legacy.p12" atakatak -nokeys -legacy

mkdir -p "$tmp/java/local/takx/autoconfig"
cat > "$tmp/java/local/takx/autoconfig/Show.java" <<'JAVA'
package local.takx.autoconfig;

public class Show {
    public static void main(String[] args) throws Exception {
        ServerPackage p = ServerPackage.read(java.nio.file.Path.of(args[0]));
        System.out.println("name=" + p.name);
        System.out.println("server=" + p.host + ":" + p.port);
        System.out.println("ca=" + p.caFileName);
        System.out.println("password=" + p.caPassword);
        System.out.println("bytes=" + java.util.HexFormat.of().formatHex(
                java.security.MessageDigest.getInstance("SHA-256").digest(p.caBytes)));
    }
}
JAVA
javac --release 17 -d "$tmp/classes" "$here/src/local/takx/autoconfig/ServerPackage.java" \
    "$tmp/java/local/takx/autoconfig/Show.java" || exit 1

failures=0
check() {
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}
make() { (cd "$tmp/work" && timeout 30 bash "$script" "$@" > "$tmp/output" 2>&1); }
said() { grep -qiF -- "$1" "$tmp/output"; }
unsaid() { ! said "$1"; }
read_back() { java -cp "$tmp/classes" local.takx.autoconfig.Show "$1" > "$tmp/read" 2>&1; }
has() { grep -qxF -- "$1" "$tmp/read"; }
sum() { sha256sum "$1" | cut -d' ' -f1; }

# Port 1 is closed, so the server name cannot be checked.
make --name 'Tak & "Co" <LAN>' --address 127.0.0.1 --port 1 --ca "$other" --out out.zip < <(printf '%s\n' 'se cret<&"')
check "switches make a package" test -f "$tmp/work/out.zip"
read_back "$tmp/work/out.zip"
check "plugin reads the name" has 'name=Tak & "Co" <LAN>'
check "plugin reads the server" has 'server=127.0.0.1:1'
check "plugin reads the truststore name" has 'ca=other.p12'
check "plugin reads the typed password" has 'password=se cret<&"'
check "truststore is unchanged" has "bytes=$(sum "$other")"
check "password is not printed" unsaid 'se cret'
check "closed port is reported" said "could not check"
check "package lists its files" python3 -c '
import sys, zipfile, xml.etree.ElementTree as E
z = zipfile.ZipFile(sys.argv[1])
listed = [c.get("zipEntry") for c in E.fromstring(z.read("MANIFEST/manifest.xml")).iter("Content")]
sys.exit(0 if sorted(listed) == sorted(["certs/config.pref", "certs/other.p12"]) and set(listed) <= set(z.namelist()) else 1)
' "$tmp/work/out.zip"

# Everything required by switch: no questions; default port, output name and password.
make --name 'Test (LAN)' --address 192.0.2.1 --ca "$ca" < /dev/null
check "default output is in configs" test -f "$configs/test-lan.zip"
read_back "$configs/test-lan.zip"
check "default port and password" bash -c 'grep -qx server=192.0.2.1:8089 "$1" && grep -qx password=atakatak "$1"' _ "$tmp/read"
check "no questions with all switches" unsaid "?"

# Nothing by switch: asks, and offers the one truststore in configs.
make < <(printf 'Asked One\n192.0.2.2\n\n\n\n')
read_back "$configs/asked-one.zip"
check "answers make a package" has 'name=Asked One'
check "asked address" has 'server=192.0.2.2:8089'
check "offered truststore is used" has 'ca=truststore-Test.p12'

# Some by switch: asks only for the rest.
make --address 192.0.2.3 < <(printf 'Half\n9000\n\nhalf.zip\n')
read_back "$tmp/work/half.zip"
check "mixed switches and answers" has 'server=192.0.2.3:9000'
check "does not ask for what was given" unsaid "Server address"

before=$(sum "$configs/test-lan.zip")
make --name 'Test (LAN)' --address 192.0.2.9 --ca "$ca" < /dev/null
status=$?
check "does not overwrite unasked" test "$status" -ne 0 -a "$(sum "$configs/test-lan.zip")" = "$before"
make --name 'Test (LAN)' --address 192.0.2.9 --ca "$ca" --force < /dev/null
read_back "$configs/test-lan.zip"
check "--force overwrites" has 'server=192.0.2.9:8089'

refused() {
  rm -f "$tmp/work/no.zip"
  make --out no.zip "$@" < /dev/null
  local status=$?
  [ "$status" -ne 0 ] && [ "$status" -ne 124 ] && [ ! -e "$tmp/work/no.zip" ]
}
check "missing address with no answer fails" refused --name x --ca "$ca"
check "wrong CA password fails" refused --name x --address 192.0.2.1 --ca "$other"
check "a private key is refused" refused --name x --address 192.0.2.1 --ca "$tmp/work/admin.p12"
check "the refusal says why" said "private key"
check "address with a port is refused" refused --name x --address 192.0.2.1:8089 --ca "$ca"
check "bad port is refused" refused --name x --address 192.0.2.1 --port 70000 --ca "$ca"
check "missing CA file is refused" refused --name x --address 192.0.2.1 --ca nothing.p12

make --name old --address 192.0.2.1 --ca legacy.p12 --out legacy.zip < /dev/null
check "old-style truststore works" test -f "$tmp/work/legacy.zip"

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("",0)); print(s.getsockname()[1])')
openssl s_server -accept "$port" -cert "$tmp/cert.pem" -key "$tmp/key.pem" -quiet < <(sleep 60) > /dev/null 2>&1 &
server_pid=$!
sleep 1
make --name a --address 127.0.0.1 --port "$port" --ca "$ca" --out a.zip < /dev/null
check "named address: no warning" bash -c '! grep -qiE "warning|could not check" "$1"' _ "$tmp/output"
make --name b --address 127.0.0.2 --port "$port" --ca "$ca" --out b.zip < /dev/null
check "unnamed address: warns" said "not named in the server's certificate"
check "unnamed address: still makes it" test -f "$tmp/work/b.zip"

if [ "$failures" -gt 0 ]; then echo "$failures FAILED"; exit 1; fi
echo "all tests passed"

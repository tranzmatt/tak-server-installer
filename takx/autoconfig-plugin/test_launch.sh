#!/usr/bin/env bash
# Tests of takx-launch.sh against a fake TAKXConsole. The credentials are made up.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/takx dir" "$tmp/work"
cat > "$tmp/takx dir/TAKXConsole" <<'FAKE'
#!/usr/bin/env bash
{
  for v in SERVER USER PASSWORD GPSD; do
    n=TAKX_AUTOCONFIG_$v
    if [ -n "${!n+x}" ]; then printf '%s=%s\n' "$v" "${!n}"; fi
  done
  for a in "$@"; do printf 'arg=%s\n' "$a"; done
} > "$FAKE_OUT"
FAKE
chmod +x "$tmp/takx dir/TAKXConsole"
touch "$tmp/work/pkg.zip"
export FAKE_OUT=$tmp/seen
failures=0
check() {
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}
launch() { (cd "$tmp/work" && "$here/takx-launch.sh" --takx "$tmp/takx dir" "$@" > "$tmp/output" 2>&1); }
seen() { grep -qxF -- "$1" "$FAKE_OUT"; }
unseen() { ! grep -q -- "^$1=" "$FAKE_OUT"; }

secret='a b "c" $d \e '
rm -f "$FAKE_OUT"
printf 'alice\n%s\n' "$secret" | launch --server pkg.zip --gpsd 192.0.2.1:2947 -- -headless 'two words'
check "TAKX starts" test -f "$FAKE_OUT"
check "package path is absolute" seen "SERVER=$tmp/work/pkg.zip"
check "user arrives" seen "USER=alice"
check "password arrives unchanged" seen "PASSWORD=$secret"
check "gpsd arrives" seen "GPSD=192.0.2.1:2947"
check "extra arguments arrive" seen "arg=two words"
check "password is not printed" bash -c '! grep -qF -- "$1" "$2"' _ "$secret" "$tmp/output"

rm -f "$FAKE_OUT"
echo | TAKX_AUTOCONFIG_USER=old TAKX_AUTOCONFIG_PASSWORD=old launch --server pkg.zip
check "no username leaves user unset" unseen USER
check "no username leaves password unset" unseen PASSWORD

rm -f "$FAKE_OUT"
launch --gpsd 192.0.2.1 < /dev/null
check "gpsd alone asks nothing" bash -c '! grep -qi password "$1"' _ "$tmp/output"
check "gpsd alone starts TAKX" seen "GPSD=192.0.2.1"

rm -f "$FAKE_OUT"
launch --server missing.zip < /dev/null
status=$?
check "missing package fails" test "$status" -ne 0
check "missing package does not start TAKX" test ! -f "$FAKE_OUT"

# Without --takx: TAKX-CIV, else TAKX (the installer's own folder for CIV). TAKX_OPT stands in for /opt.
install_at() {
  mkdir -p "$tmp/opt/$1"
  printf '#!/usr/bin/env bash\necho %s > "$FAKE_OUT"\n' "$1" > "$tmp/opt/$1/TAKXConsole"
  chmod +x "$tmp/opt/$1/TAKXConsole"
}
found() { rm -f "$FAKE_OUT"; TAKX_OPT=$tmp/opt "$here/takx-launch.sh" > "$tmp/output" 2>&1 < /dev/null; }

install_at TAKX-GOV
found
status=$?
check "no CIV install fails" test "$status" -ne 0 -a ! -f "$FAKE_OUT"
check "and says where it looked" grep -qF "$tmp/opt/TAKX-CIV or $tmp/opt/TAKX" "$tmp/output"
install_at TAKX
found
check "finds TAKX" seen "TAKX"
check "says which it uses" grep -qF "$tmp/opt/TAKX" "$tmp/output"
install_at TAKX-CIV
found
check "prefers TAKX-CIV when both are there" seen "TAKX-CIV"

if [ "$failures" -gt 0 ]; then echo "$failures FAILED"; exit 1; fi
echo "all tests passed"

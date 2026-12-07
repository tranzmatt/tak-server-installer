#!/usr/bin/env bash
# install-takx.sh - wrapper around the TAKX install4j shell installer.
#
# Run it from the same folder as takx-unix-jdk*-<version>.sh.
#   * Stops on arm64: TAKX's own libraries are x86-64 only, so it would not start.
#   * With --allow-arm64 (or --system-java) it skips the bundled x64 JRE and uses a
#     system JDK 17.
#   * Installs headless/unattended by default (use --gui or --console to change).
#   * Says where the install will go before it starts. The TAKX installer picks
#     its own folders; this stops rather than let you think it used yours.
#   * Stops if that product is already installed, unless you pass --upgrade.
#
# Run with --help for all options.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- defaults -------------------------------------------------------------
INSTALLER=""
VARIANT=""
PREFIX=""
INSTALL_DIR=""
DATA_DIR=""
SYMLINK_DIR=""          # empty = no symlinks
MENU=false              # desktop menu entries / program group
DESKTOP_LINK=false
MODE="auto"             # auto | quiet | console | gui
SYSTEM_JAVA=auto        # auto | yes | no
JAVA_HOME_ARG=""
INSTALL_JAVA=auto       # auto | no : install Java 17 from apt when a system JDK 17 is needed and missing
TEMP_DIR=""
OVERWRITE=false
UPGRADE=false
ALLOW_ARM64=false
DRY_RUN=false
KEEP_TEMP=false
EXTRA_ARGS=()

usage() {
cat <<'EOF'
install-takx.sh - install TAKX from its install4j .sh installer, headless,
                  on x86-64.

USAGE
  ./install-takx.sh [options] [-- extra installer args]

  Run it from the folder containing the takx-*.sh installer (or use
  --installer). Start with --dry-run to see exactly what would happen.

WHAT IT DOES
  1. Locates the installer .sh.
     On arm64 it stops here: TAKX 5.8 installs, but its map engine is built
     only for x86-64, so it will not start. --allow-arm64 installs anyway.
  2. On arm64 (or with --system-java) skips the bundled x64 JRE and finds a
     system JDK 17. The installer requires exactly Java 17; 11/21 are rejected.
  3. Works out where the installer will put it (see LOCATIONS), and stops if
     that product is already installed or you asked for another folder.
  4. Runs the installer unattended (-q -console) unless told otherwise.

SELECTION
  --installer FILE     Installer .sh to use.
                       Default: the only takx-*.sh in this script's folder.
  --variant NAME       Label used in messages and the varfile.
                       Default: read from the installer, e.g. takx-civ.

LOCATIONS
  The TAKX installer chooses its own folders, whatever it is told:
    install   where that product is already installed, else /opt/NAME
    data      /usr/local/NAME  (database, users, projects)
  NAME is TAKX (for CIV), TAKX-GOV or TAKX-MIL.

  --upgrade            Install over the copy of this product already there.
  --dir DIR, --data-dir DIR, --prefix DIR
                       Accepted only when they agree with the above; otherwise
                       the script stops before changing anything.
  --symlink-dir DIR    Create launcher symlinks in DIR.
                       Default: none. The installer would otherwise use
                       /usr/local/bin and variants would overwrite each other.
  --menu               Create desktop menu entries. Default: off.
  --desktop-link       Ask for a desktop link. The installer may make one anyway.

JAVA
  --system-java        Skip the bundled JRE; use a system JDK 17.
                       Default on arm64/aarch64.
  --bundled-java       Force the bundled JRE (it is x64: fails on arm64).
  --java-home DIR      JDK 17 to use (implies --system-java).
                       Otherwise searched in order: INSTALL4J_JAVA_HOME,
                       JAVA_HOME, /usr/lib/jvm/*, /opt/java*, java on PATH.
  --no-install-java    If no JDK 17 is found, stop instead of installing one.
                       Default: install it with apt. Ubuntu 22.04/24.04 and
                       Debian 12 use their own openjdk-17 packages; Debian 13
                       (trixie) has none, so the Azul Zulu 17 apt repository
                       is added and zulu17-jdk, -jdk-headless, -jre and
                       -jre-headless are installed (amd64 and arm64).

MODE
  --quiet, -q          Unattended, no prompts (default). Needs no display.
  --console, -c        Text-mode wizard; answer prompts in the terminal.
                       Use this if --quiet skips an option you need to set.
  --gui                Graphical wizard (needs a display).
  --overwrite          Overwrite existing files when unattended.

MISC
  --allow-arm64        Install on arm64 although TAKX will not start there
                       (for experiments, or a build that does ship arm64).
  --temp-dir DIR       Where the ~400 MB payload is extracted.
                       Use if /tmp is small.
  --keep-temp          Keep the extracted files after a run (debugging).
  --no-sudo            Do not re-run under sudo (the installer will then fail
                       unless you are already root).
  --dry-run            Print the varfile and command; install nothing.
  -h, --help           Show this help.
  -- ARGS...           Everything after -- is passed to the installer as-is
                       (e.g. -- -Vsome.var=value, -- -splash TAKX).

EXAMPLES
  Preview, no changes:
    ./install-takx.sh --dry-run

  Default unattended install:
    ./install-takx.sh

  Install a newer version over the one already there:
    ./install-takx.sh --upgrade

  Specific JDK:
    sudo ./install-takx.sh --java-home /usr/lib/jvm/java-17-openjdk-arm64

  Answer prompts yourself, but still skip the symlinks and stay headless:
    sudo ./install-takx.sh --console

  Want a command on PATH for just this variant:
    sudo ./install-takx.sh --symlink-dir /opt/takx-civ/bin

NOTES
  * The installer refuses to run unless it is root ("You must be logged in
    as root"). The script therefore re-runs itself with sudo automatically
    (you will get a sudo password prompt). --dry-run never needs root.
    --no-sudo disables the automatic re-run.
  * Exit status is the installer's. Failed runs: retry with --keep-temp, and
    send the output.
  * On arm64, if the install dir ends up with an x64 jre/ folder, the script
    moves it to jre.x64 and links jre to your arm64 JDK 17.
EOF
}

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

# ---- args -----------------------------------------------------------------
ORIG_ARGS=("$@")
NO_SUDO=false
while [ $# -gt 0 ]; do
  case "$1" in
    --installer)    INSTALLER="${2:?}"; shift 2;;
    --variant)      VARIANT="${2:?}"; shift 2;;
    --prefix)       PREFIX="${2:?}"; shift 2;;
    --dir)          INSTALL_DIR="${2:?}"; shift 2;;
    --data-dir)     DATA_DIR="${2:?}"; shift 2;;
    --symlink-dir)  SYMLINK_DIR="${2:?}"; shift 2;;
    --menu)         MENU=true; shift;;
    --desktop-link) DESKTOP_LINK=true; shift;;
    --system-java)  SYSTEM_JAVA=yes; shift;;
    --bundled-java) SYSTEM_JAVA=no; shift;;
    --no-install-java) INSTALL_JAVA=no; shift;;
    --java-home)    JAVA_HOME_ARG="${2:?}"; SYSTEM_JAVA=yes; shift 2;;
    --quiet|-q)     MODE=quiet; shift;;
    --console|-c)   MODE=console; shift;;
    --gui)          MODE=gui; shift;;
    --overwrite)    OVERWRITE=true; shift;;
    --upgrade)      UPGRADE=true; shift;;
    --allow-arm64)  ALLOW_ARM64=true; shift;;
    --temp-dir)     TEMP_DIR="${2:?}"; shift 2;;
    --keep-temp)    KEEP_TEMP=true; shift;;
    --dry-run)      DRY_RUN=true; shift;;
    --no-sudo)      NO_SUDO=true; shift;;
    -h|--help)      usage; exit 0;;
    --)             shift; EXTRA_ARGS=("$@"); break;;
    *)              die "unknown option: $1 (see --help)";;
  esac
done

# ---- architecture ---------------------------------------------------------
ARCH="$(uname -m)"
case "$ARCH" in
  aarch64|arm64|armv8*) IS_ARM=true;;
  *)                    IS_ARM=false;;
esac
if $IS_ARM && ! $ALLOW_ARM64; then
  die "this is an arm64 machine. TAKX 5.8 would install, but it will not start: its map engine (libtakengine) and
the libraries under it are built only for x86-64. Run TAKX on an x86-64 machine, or use a web or Android client here.
--allow-arm64 installs anyway."
fi

# ---- find the installer ---------------------------------------------------
if [ -z "$INSTALLER" ]; then
  shopt -s nullglob
  # exclude this script
  candidates=()
  for f in "$HERE"/takx-*.sh; do candidates+=("$f"); done
  shopt -u nullglob
  [ "${#candidates[@]}" -eq 1 ] || die "expected exactly one takx-*.sh in $HERE (found ${#candidates[@]}); use --installer FILE"
  INSTALLER="${candidates[0]}"
fi
[ -f "$INSTALLER" ] || die "installer not found: $INSTALLER"
grep -aq 'INSTALL4J' "$INSTALLER" || die "$INSTALLER does not look like an install4j installer"
INSTALLER="$(cd "$(dirname "$INSTALLER")" && pwd)/$(basename "$INSTALLER")"

# ---- read variant info embedded in the installer --------------------------
# The .sh ends with a gzipped tar whose i4jparams.conf holds buildFlavor
# (e.g. civ), applicationShortName (takx) and releaseVersion (5.8.0).
read_embedded() {  # $1 = variable name -> value (empty if unavailable)
  local n
  n="$(grep -a -m1 -o 'tail -c [0-9][0-9]*' "$INSTALLER" 2>/dev/null | awk '{print $3}')" || true
  [ -n "$n" ] || return 0
  { tail -c "$n" "$INSTALLER" | gunzip 2>/dev/null | tar xOf - i4jparams.conf 2>/dev/null; } 2>/dev/null \
    | tr -d '\r' | grep -a -m1 "<variable name=\"$1\" value=" \
    | sed -n 's/.*value="\([^"]*\)".*/\1/p' || true
}
EMB_NAME="$(read_embedded applicationShortName || true)"
EMB_FLAVOR="$(read_embedded buildFlavor || true)"
EMB_VERSION="$(read_embedded releaseVersion || true)"
EMB_ID="$(read_embedded applicationId || true)"
EMB_FULL="$(read_embedded applicationFullName || true)"

# ---- variant / paths ------------------------------------------------------
VARIANT_SRC="--variant"
if [ -z "$VARIANT" ]; then
  if [ -n "$EMB_NAME" ] && [ -n "$EMB_FLAVOR" ]; then
    VARIANT="$EMB_NAME-$EMB_FLAVOR"; VARIANT_SRC="installer metadata"
  else
    VARIANT="$(basename "$HERE" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._\n-' '-')"
    VARIANT_SRC="folder name (installer metadata unreadable)"
  fi
fi
VARIANT="$(printf '%s' "$VARIANT" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._-' '-' | sed 's/-*$//')"
# ---- where the installer will put it ---------------------------------------
# The TAKX installer sets both folders itself, over -dir and the varfile: the folder this product is
# registered in, else /opt/NAME, and /usr/local/NAME for data. (The TAKX_* variables are for the test.)
OPT="${TAKX_OPT:-/opt}"
DATA_BASE="${TAKX_DATA_BASE:-/usr/local}"
REGISTRY="${TAKX_REGISTRY:-/etc/.java/.systemPrefs/com/install4j/installations/prefs.xml}"
[ -n "$EMB_ID" ] && [ -n "$EMB_FULL" ] || die "cannot read the product's name from $INSTALLER, so cannot tell where it would install"

registered_dir() {  # the folder this product is recorded as installed in, if it is still there
  local d
  d="$(sed -n "s/.*key=\"instdir$EMB_ID\" value=\"\([^\"]*\)\".*/\1/p" "$REGISTRY" 2>/dev/null | tail -n1)" || true
  if [ -n "$d" ] && [ -d "$d/.install4j" ]; then printf '%s' "$d"; fi
}
EXISTING="$(registered_dir)"
if [ -z "$EXISTING" ] && [ -d "$OPT/$EMB_FULL/.install4j" ]; then EXISTING="$OPT/$EMB_FULL"; fi
TARGET="${EXISTING:-$OPT/$EMB_FULL}"
TARGET_DATA="$DATA_BASE/$EMB_FULL"

wrong() {
  die "$1 $2 would be ignored: the TAKX installer chooses its own folder, here $3.
Leave $1 out to accept that. To pick the install folder yourself, run with --console, without $1,
and type it when the installer asks (it asks only when this product is not installed yet)."
}
[ -z "$INSTALL_DIR" ] || [ "${INSTALL_DIR%/}" = "$TARGET" ] || wrong --dir "$INSTALL_DIR" "$TARGET"
[ -z "$DATA_DIR" ] || [ "${DATA_DIR%/}" = "$TARGET_DATA" ] || wrong --data-dir "$DATA_DIR" "$TARGET_DATA"
[ -z "$PREFIX" ] || [ "${PREFIX%/}" = "$(dirname "$TARGET")" ] || wrong --prefix "$PREFIX" "$TARGET"
INSTALL_DIR="$TARGET"
DATA_DIR="$TARGET_DATA"

if [ -n "$EXISTING" ] && ! $UPGRADE && ! $DRY_RUN; then
  die "$EMB_FULL is already installed in $EXISTING. Running the installer again replaces it.
Pass --upgrade to do that, or remove it first: sudo $EXISTING/uninstall"
fi

# ---- root (before Java, which may have to be installed) -------------------------
# The installer itself aborts with "You must be logged in as root", so re-run
# this script under sudo (a dry run never needs root).
if [ "$(id -u)" -ne 0 ] && ! $DRY_RUN && ! $NO_SUDO; then
  command -v sudo >/dev/null 2>&1 || die "the installer must run as root and sudo is not available"
  info "installer requires root - re-running with sudo"
  exec sudo "$0" "${ORIG_ARGS[@]}"
fi

# ---- java --------------------------------------------------
if [ "$SYSTEM_JAVA" = auto ]; then
  if $IS_ARM; then SYSTEM_JAVA=yes; else SYSTEM_JAVA=no; fi
fi

java_major() {  # prints major version of the java binary at $1, or nothing
  local out
  out="$("$1" -version 2>&1 | head -n1)" || return 0
  # openjdk version "17.0.17" ... / java version "1.8.0_x"
  out="$(printf '%s' "$out" | sed -n 's/.*version "\([0-9]*\)\.\([0-9]*\).*/\1 \2/p')"
  set -- $out
  if [ "${1:-}" = 1 ]; then echo "${2:-}"; else echo "${1:-}"; fi
}

elf_arch() {  # prints x86_64, aarch64 or unknown for the ELF file $1 (no "file" command needed)
  local m
  m="$(od -An -tx1 -j18 -N2 "$1" 2>/dev/null | tr -d ' \n')"
  case "$m" in 3e00) echo x86_64;; b700) echo aarch64;; *) echo unknown;; esac
}

# Install a JDK 17 with apt. Ubuntu and Debian 12 have openjdk-17; Debian 13 (trixie) does not, so use Azul Zulu 17.
install_java17() {
  command -v apt-get >/dev/null 2>&1 || die "no Java 17 found, and this is not an apt system. Install a JDK 17 and pass --java-home DIR."
  export DEBIAN_FRONTEND=noninteractive
  local deb_arch key_url key_file ok n tmp policy
  deb_arch="$(dpkg --print-architecture)"
  case "$deb_arch" in amd64|arm64) ;; *) die "no Java 17 package set for CPU architecture $deb_arch. Install a JDK 17 and pass --java-home DIR.";; esac
  info "installing Java 17 ..."
  apt-get update
  apt-get install -y ca-certificates curl gnupg
  policy="$(apt-cache policy openjdk-17-jdk 2>/dev/null || true)"   # captured first: grep -q closing the pipe would fail under pipefail
  if grep -q 'Candidate: [0-9]' <<<"$policy"; then
    apt-get install -y openjdk-17-jdk openjdk-17-jdk-headless openjdk-17-jre openjdk-17-jre-headless \
      || die "could not install the OpenJDK 17 packages"
    return 0
  fi
  info "OpenJDK 17 is not in this system's repositories: adding the Azul Zulu repository"
  key_url="https://repos.azul.com/azul-repo.key"
  key_file="/etc/apt/keyrings/azul.asc"
  mkdir -p /etc/apt/keyrings
  ok=false
  for n in 1 2 3 4 5; do
    tmp="$(mktemp)"
    if curl -fsSL --connect-timeout 15 --max-time 60 -o "$tmp" "$key_url" \
       && grep -q -- "-----BEGIN PGP PUBLIC KEY BLOCK-----" "$tmp" \
       && install -m 0644 "$tmp" "$key_file"; then
      ok=true; rm -f "$tmp"; break
    fi
    rm -f "$tmp"
    echo "  Azul key download failed (attempt $n of 5)" >&2
    [ "$n" -lt 5 ] && sleep $((n * 3))
  done
  $ok || die "could not download the Azul signing key from $key_url. Check this machine's internet connection, then run again."
  echo "deb [signed-by=$key_file] https://repos.azul.com/zulu/deb stable main" > /etc/apt/sources.list.d/zulu.list
  apt-get update
  apt-get install -y zulu17-jdk zulu17-jdk-headless zulu17-jre zulu17-jre-headless \
    || die "could not install the Azul Zulu 17 packages"
}

find_java17() {
  local cand j
  local cands=()
  [ -n "$JAVA_HOME_ARG" ]        && cands+=("$JAVA_HOME_ARG")
  [ -n "${INSTALL4J_JAVA_HOME:-}" ] && cands+=("$INSTALL4J_JAVA_HOME")
  [ -n "${JAVA_HOME:-}" ]        && cands+=("$JAVA_HOME")
  for j in /usr/lib/jvm/*17* /usr/lib/jvm/*/ /opt/java/*17* /opt/jdk*17* /usr/local/*17*; do
    [ -d "$j" ] && cands+=("${j%/}")
  done
  if command -v java >/dev/null 2>&1; then
    cands+=("$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")")
  fi
  for cand in "${cands[@]}"; do
    [ -x "$cand/bin/java" ] || continue
    if [ "$(java_major "$cand/bin/java")" = 17 ]; then
      echo "$cand"; return 0
    fi
  done
  return 1
}

JAVA17=""
if [ "$SYSTEM_JAVA" = yes ]; then
  if ! JAVA17="$(find_java17)"; then
    if [ -n "$JAVA_HOME_ARG" ] || [ "$INSTALL_JAVA" = no ]; then
      die "no Java 17 found. Install a JDK 17 (Ubuntu/Debian 12: 'sudo apt install openjdk-17-jdk'; Debian 13: see --help) or pass --java-home DIR.
The installer requires exactly Java 17."
    elif $DRY_RUN; then
      info "no Java 17 found: a real run would install one (Ubuntu/Debian 12: openjdk-17, Debian 13: Azul Zulu 17)"
      JAVA17="<Java 17 would be installed>"
    else
      [ "$(id -u)" -eq 0 ] || die "no Java 17 found and installing it needs root: run with sudo (or install a JDK 17 and re-run)"
      install_java17
      JAVA17="$(find_java17)" || die "installed Java 17 but could not find it under /usr/lib/jvm. Pass --java-home DIR."
    fi
  fi
  if [ -d "$JAVA17" ]; then
    [ -x "$JAVA17/bin/javac" ] || echo "WARNING: $JAVA17 has no javac (JRE only?). If the installer fails, install a full JDK 17." >&2
    if $IS_ARM && [ -f "$JAVA17/bin/java" ] && [ "$(elf_arch "$JAVA17/bin/java")" = x86_64 ]; then
      die "$JAVA17 is an x86-64 JDK on an arm machine"
    fi
  fi
fi

# ---- mode -----------------------------------------------------------------
if [ "$MODE" = auto ]; then
  MODE=quiet      # unattended by default: repeatable, works with no display
fi

# ---- permissions check ----------------------------------------------------
check_writable() {  # nearest existing ancestor must be writable
  local p="$1"
  while [ ! -e "$p" ]; do p="$(dirname "$p")"; done
  [ -w "$p" ]
}
for d in "$INSTALL_DIR" "$DATA_DIR"; do
  $DRY_RUN && break
  check_writable "$d" || die "cannot write to $d - run with sudo, or choose --prefix/--dir/--data-dir under your home"
done
if [ -n "$SYMLINK_DIR" ] && ! $DRY_RUN; then
  check_writable "$SYMLINK_DIR" || die "cannot write symlinks to $SYMLINK_DIR - run with sudo or pick another --symlink-dir"
fi

# ---- varfile --------------------------------------------------------------
VARFILE="$(mktemp "${TMPDIR:-/tmp}/takx-install.XXXXXX.varfile")"
trap 'rm -f "$VARFILE"' EXIT
{
  echo "# generated by install-takx.sh for variant: $VARIANT"
  echo "sys.languageId=en"
  echo "sys.installationDir=$INSTALL_DIR"
  echo "projectDataDir=$DATA_DIR"
  echo "# empty = do not create launcher symlinks (installer default is /usr/local/bin)"
  echo "sys.symlinkDir=$SYMLINK_DIR"
  if $MENU; then echo 'sys.programGroupDisabled$Boolean=false'; else echo 'sys.programGroupDisabled$Boolean=true'; fi
  echo "createDesktopLinkAction\$Boolean=$DESKTOP_LINK"
} > "$VARFILE"

# ---- assemble command -----------------------------------------------------
ARGS=()
case "$MODE" in
  quiet)   ARGS+=(-q -console);;
  console) ARGS+=(-c);;
  gui)     ;;
esac
ARGS+=(-varfile "$VARFILE")
[ "$MODE" = quiet ] && ARGS+=(-dir "$INSTALL_DIR")
$OVERWRITE && ARGS+=(-overwrite)
[ "${#EXTRA_ARGS[@]}" -gt 0 ] && ARGS+=("${EXTRA_ARGS[@]}")

ENVV=()
if [ "$SYSTEM_JAVA" = yes ]; then
  ENVV+=(INSTALL4J_DISABLE_BUNDLED_JRE=true "INSTALL4J_JAVA_HOME=$JAVA17")
fi
[ -n "$TEMP_DIR" ] && { mkdir -p "$TEMP_DIR"; ENVV+=("INSTALL4J_TEMP=$TEMP_DIR"); }
$KEEP_TEMP && ENVV+=(INSTALL4J_KEEP_TEMP=yes)

info "installer : $INSTALLER"
info "arch      : $ARCH  | java: ${JAVA17:-bundled JRE}"
info "variant   : $VARIANT  (from $VARIANT_SRC${EMB_VERSION:+, version $EMB_VERSION})"
info "install   : $INSTALL_DIR${EXISTING:+  (replaces the install there; needs --upgrade)}"
info "data dir  : $DATA_DIR"
info "symlinks  : ${SYMLINK_DIR:-none}"
info "menu/desktop: $MENU / $DESKTOP_LINK"
info "mode      : $MODE"
info "varfile   :"; sed 's/^/      /' "$VARFILE"
info "command   : ${ENVV[*]:-} sh $INSTALLER ${ARGS[*]}"

if $DRY_RUN; then
  info "dry run - nothing executed"
  exit 0
fi

# An arm64 install has jre as a link to the system JDK. An installer writing into jre would write into
# that JDK, so put the original runtime back first.
relink=""
if [ -L "$INSTALL_DIR/jre" ]; then
  relink="$(readlink "$INSTALL_DIR/jre")"
  rm "$INSTALL_DIR/jre"
  if [ -d "$INSTALL_DIR/jre.x64" ]; then mv "$INSTALL_DIR/jre.x64" "$INSTALL_DIR/jre"; fi
fi

rc=0
env "${ENVV[@]}" sh "$INSTALLER" "${ARGS[@]}" || rc=$?

if [ $rc -eq 0 ]; then
  # Go by the installer's own record of where it went.
  actual="$(registered_dir)"
  INSTALL_DIR="${actual:-$INSTALL_DIR}"
  info "done. Installed to $INSTALL_DIR"
fi

# The installer ships an x64 runtime in jre/. On arm64 that cannot run, so point jre at the arm64 JDK 17.
# Also after a failed run, so an install that worked before still starts.
link_to=""
if $IS_ARM && [ -d "$INSTALL_DIR/jre" ] && [ ! -L "$INSTALL_DIR/jre" ] && [ -f "$INSTALL_DIR/jre/bin/java" ] \
   && [ "$(elf_arch "$INSTALL_DIR/jre/bin/java")" = x86_64 ]; then
  if [ $rc -eq 0 ]; then link_to="$JAVA17"; else link_to="$relink"; fi
fi
if [ -n "$link_to" ]; then
  info "replacing the x64 runtime in $INSTALL_DIR/jre with a link to $link_to"
  if [ -e "$INSTALL_DIR/jre.x64" ]; then
    echo "NOTE: $INSTALL_DIR/jre.x64 already exists; left $INSTALL_DIR/jre as it is. Replace it yourself:" >&2
    echo "      rm -rf '$INSTALL_DIR/jre' && ln -s '$link_to' '$INSTALL_DIR/jre'" >&2
  else
    mv "$INSTALL_DIR/jre" "$INSTALL_DIR/jre.x64" && ln -s "$link_to" "$INSTALL_DIR/jre" \
      || echo "WARNING: could not swap the runtime. Do it by hand: mv '$INSTALL_DIR/jre' '$INSTALL_DIR/jre.x64' && ln -s '$link_to' '$INSTALL_DIR/jre'" >&2
  fi
elif [ -n "$relink" ] && [ ! -e "$INSTALL_DIR/jre" ] && [ -d "$INSTALL_DIR" ]; then
  ln -s "$relink" "$INSTALL_DIR/jre"
fi
exit $rc

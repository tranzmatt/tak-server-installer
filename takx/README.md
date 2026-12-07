# TAKX installer wrapper

`install-takx.sh` installs TAKX (for example TAKX-CIV) from its install4j shell installer, `takx-unix-jdk*-<version>.sh`, on x86-64.

**TAKX does not run on a Raspberry Pi or other arm64 machine.** The 5.8 builds checked (CIV, GOV, MIL) ship their map engine, `libtakengine`, only for x86-64. They install, and with an arm64 Java they begin to start, then fail with `EngineLibrary: Failed to load native libraries`. The script stops on arm64; `--allow-arm64` installs anyway, for experiments or a future build that includes arm64.

What it changes compared with running the installer directly:

- **arm64** (with `--allow-arm64`): skips the installer's bundled x64 Java and uses a system JDK 17 instead. The installer accepts only Java 17, not 11 or 21.
- **Unattended:** installs with no prompts and no display by default (`--console` or `--gui` to change).
- **No surprises about folders:** the TAKX installer chooses its own, whatever it is told, so the script works them out first and says what they are (see below). It creates no `/usr/local/bin` symlinks or menu entries.
- **Root:** the installer only runs as root, so the script re-runs itself with sudo. `--dry-run` never needs root.

## Usage

The script looks for the installer in its own folder. From this repo, point it at the installer instead:

```bash
./takx/install-takx.sh --installer /path/to/takx-unix-jdk17-<version>.sh --dry-run   # preview
./takx/install-takx.sh --installer /path/to/takx-unix-jdk17-<version>.sh             # install
```

Run `./takx/install-takx.sh --help` for every option (paths, Java, mode, temp dir).

## Where TAKX goes

| Product | Install folder | Data folder |
|---|---|---|
| CIV | `/opt/TAKX` | `/usr/local/TAKX` |
| GOV | `/opt/TAKX-GOV` | `/usr/local/TAKX-GOV` |
| MIL | `/opt/TAKX-MIL` | `/usr/local/TAKX-MIL` |

If a product is already installed, a new run goes back into that folder, wherever it is, and replaces it. The script stops and says so; pass `--upgrade` to go ahead. `--dir`, `--data-dir` and `--prefix` cannot move an install: if they disagree with the table the script stops before changing anything.

To install somewhere else, such as `/opt/TAKX-CIV`, remove any existing copy, run with `--console` and type the folder when the installer asks. Later runs with `--upgrade` go back to that folder. The data folder stays as in the table.

## Java 17

On a system JDK (always on arm64, or with `--system-java`) the script finds a Java 17 itself, and **installs one with apt if there is none** (it needs root, which it already asks for with sudo; `--no-install-java` turns this off):

| OS | Java 17 source |
|---|---|
| Ubuntu 22.04, Ubuntu 24.04, Debian 12 | the OS's own `openjdk-17-jdk`, `-jdk-headless`, `-jre`, `-jre-headless` |
| Debian 13 (trixie), Raspberry Pi OS trixie | Debian 13 has no OpenJDK 17, so the Azul Zulu apt repository is added and `zulu17-jdk`, `zulu17-jdk-headless`, `zulu17-jre`, `zulu17-jre-headless` are installed (amd64 and arm64) |

To use a JDK 17 you already have somewhere else, pass `--java-home /path/to/jdk-17`.

## With `--allow-arm64`: the bundled runtime

The installer carries an x64 Java runtime. On arm64 the script tells the installer not to use it, and after the install, if `<install dir>/jre` is an x64 runtime, it moves it to `jre.x64` and links `jre` to the arm64 JDK 17. Before an upgrade it puts the original `jre` back, so the installer cannot write into your system JDK.

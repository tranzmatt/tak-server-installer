# TAKX auto-configure: TAK server connection

## Intent
A TAKX client comes up already pointed at a custom TAK server and gpsd, without
setting up each GUI by hand.

## Goals, non-goals, anti-goals
- Goal: `TAKX_AUTOCONFIG_SERVER=/path/to/package.zip` adds that server and enrolls.
- Goal: a launcher script asks for the TAK username and password.
- Not now: GOV and MIL, callsign/team presets, client-.p12 (non-enrollment) packages.
- Failure even if it works: a password written to a file of ours or to a log, or a
  duplicate connection on every start.

## Constraints
TAKX 5.8, Java 17, CIV first. TAK server connections are saved once per install
(`ProgramProperties.xml`) and shared by all projects, so one enrollment is enough.
(Corrected after testing: the design first said they were saved per project.)

## Approaches
1. Startup plugin calling TAKX's own connection API (chosen: no GUI step).
2. Writing preference files: cannot supply certificates or credentials.
3. Importing the zip by hand: needs the GUI each time.

## Design (as approved)
- The plugin reads address and truststore from the existing enrollment package;
  switching LAN/NetBird means naming the other zip.
- The launcher passes username and password to TAKX in the environment and saves
  them nowhere itself. TAKX may cache them in its own credential store.
- An install that already has the connection (by name) reuses it.

## Left to the builder
Builder's call: how "the same server" is recognized.

## Added after testing (approved)
Naming one package switches off the other connections that came from a package with
the same truststore (the same server under another address), only after the named one
has a client certificate. Other connections are left as they are.

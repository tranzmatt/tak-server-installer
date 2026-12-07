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
TAKX 5.8, Java 17, CIV first. Connections are saved per project, so each new
project enrolls again and the server issues another client certificate.

## Approaches
1. Startup plugin calling TAKX's own connection API (chosen: no GUI step).
2. Writing preference files: cannot supply certificates or credentials.
3. Importing the zip by hand: needs the GUI each time.

## Design (as approved)
- The plugin reads address and truststore from the existing enrollment package;
  switching LAN/NetBird means naming the other zip.
- The launcher passes username and password to TAKX in the environment and saves
  them nowhere itself. TAKX may cache them in its own credential store.
- A project that already has the connection (by name) reuses it.

## Left to the builder
Builder's call: other connections in the project are left as they are.

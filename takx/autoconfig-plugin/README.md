# TAKX Auto Configure

A TAKX plugin that points a client at your TAK server and gpsd at startup, without using the GUI.
Written for TAKX-CIV 5.8, where enrollment, reconnecting after a restart and the gpsd position source
have been checked against a real TAK server. Switching between two addresses of one server has only
been checked against a test stand-in. On [Windows](#windows), only the gpsd position source has
been tried. TAKX-GOV and TAKX-MIL are untested.

## Build and install

```bash
./build.sh                    # needs a JDK 17+ and an installed TAKX-CIV
sudo rm -f /opt/TAKX-CIV/plugins/plugin.autoconfig-*.jar    # an older version, if any
sudo cp build/plugin.autoconfig-0.4.0.jar /opt/TAKX-CIV/plugins/
```

## Make an enrollment package

```bash
./make-enrollment-package.sh --name "My server (LAN)" --address 192.168.1.10 \
    --ca ../configs/truststore-MyCA-Intermediate.p12
```

Run it with no switches and it asks for each setting. The truststore is the one your TAK server
made; the script creates no certificates, and refuses a `.p12` that holds a private key. The
package goes into `../configs/` if that folder exists (`--out` names another place). It holds the
truststore and its password but no username or client certificate, so one package serves every
client. Keys, certificates and packages stay out of git: put them in `takx/configs/`.

## Start TAKX

```bash
./takx-launch.sh --server /path/to/enrollment-package.zip --gpsd 192.168.1.10:2947
```

It asks for your TAK username and password. Add `-- <TAKX arguments>` to pass more to TAKX, and
`--takx DIR` for another install (by default `/opt/TAKX-CIV`, else
`/opt/TAKX`; copy the jar into that one's `plugins/`). `--help` lists the options.

- **The package** is a TAK certificate-enrollment data package (`.zip` with a `.pref` file and a
  truststore). To use another route to the server, name that route's package.
- **Server connections are saved once per install,** and every project shares them. After the first
  successful enrollment, press Enter at the username.
- **An enrolled connection is left alone.** A changed password, truststore, address or port is not
  applied to it: remove the connection in TAKX first. The log warns when the address differs.
- **One server, two addresses.** With one package for the server's LAN address and one for its VPN
  address, the one you name is switched on and the other off, once the named one has a certificate.
  Each address enrolls once. "Same server" means the packages hold the same truststore, so two
  different servers sharing a truststore would also switch each other off. Connections you added by
  hand are not touched.
- **The password** is passed in the environment. The launcher saves it nowhere, but your own
  processes can read it while TAKX runs, and TAKX may cache it in its own credential store.
- **`--gpsd`** replaces whatever position source you picked in TAKX, for as long as it is given.

## Settings

The plugin is configured only by environment variables, read when TAKX starts. The launcher sets
them from its options, and starting `TAKXConsole` yourself works too. With none set, the plugin
changes nothing.

| Variable | Launcher | Value |
|---|---|---|
| `TAKX_AUTOCONFIG_GPSD` | `--gpsd` | `host` or `host:port` of gpsd. The port defaults to 2947. |
| `TAKX_AUTOCONFIG_SERVER` | `--server` | Full path of an enrollment package. |
| `TAKX_AUTOCONFIG_USER` | asks | Your TAK username. Needed only to enroll. |
| `TAKX_AUTOCONFIG_PASSWORD` | asks | Your TAK password. Needed only to enroll. |

### Set them once

You need to enroll only once, because TAKX saves the server connection. The gpsd position source
is different: it exists only while `TAKX_AUTOCONFIG_GPSD` is set. Start TAKX without it and TAKX
falls back to "No Location", even if gpsd was selected last time.

To use gpsd every time you start TAKX from a terminal, add this to `~/.bashrc`, then open a new
terminal:

```bash
export TAKX_AUTOCONFIG_GPSD=192.168.1.10:2947
```

A desktop icon or menu entry does not read `~/.bashrc`. For those, add this line to
`/etc/environment` (it applies to every user), then log out and back in:

```
TAKX_AUTOCONFIG_GPSD=192.168.1.10:2947
```

To stop using it, delete the line. For one terminal, `unset TAKX_AUTOCONFIG_GPSD`.

You can set `TAKX_AUTOCONFIG_SERVER` the same way if you want one package's address switched on at
every start. Do not save your password in either file.

### Check that it worked

Look for `AUTOCONFIG` in the TAKX log. The plugin acts about 10 seconds after it loads.

| Log message | Meaning |
|---|---|
| `location source is now GPSd host:port` | gpsd is selected. |
| `gpsd host:port has a fix` | Positions are arriving. |
| `gpsd host:port fix lost: ...` | gpsd is unreachable, or has had no fix for 10 seconds. The plugin keeps trying. Check that gpsd has a receiver (`cgps` or `gpsmon`) and, from another machine, that it accepts network connections. |
| `TAKX_AUTOCONFIG_GPSD is not set` | TAKX was started without the setting. |
| `added 'name' at host:port and enrolled` | The server connection was added. |
| `'name' is already set up` | The saved connection is being used. |
| `no credentials, so 'name' was not added` | First start with this package: give your username and password. |
| `'name' has no client certificate ...` | Enrollment failed. Check the username, password and that port 8446 is reachable. |
| `TAKX_AUTOCONFIG_SERVER is not set` | Normal once you have enrolled. Saved connections are left as they are. |

## Windows

The gpsd position source works on Windows TAKX too, with the jar built on Linux. Server setup
through the plugin has not been tried on Windows, and `takx-launch.sh` is for Linux only.

1. Close TAKX.
2. Copy `build/plugin.autoconfig-0.4.0.jar` into the `plugins` folder of the TAKX install, usually
   `C:\Program Files\TAKX-CIV\plugins\`. This needs administrator rights.
3. In PowerShell, save the gpsd address:

   ```powershell
   setx TAKX_AUTOCONFIG_GPSD 192.168.1.10:2947
   ```

4. Start TAKX from the Start menu. The plugin selects gpsd by itself. If there is still no position
   after 30 seconds, sign out of Windows and back in so TAKX picks up the variable.

If it does not work, search the TAKX log for `AUTOCONFIG` and see
[Check that it worked](#check-that-it-worked). No `AUTOCONFIG` lines at all means the plugin did
not load, so check the folder. To test that Windows can reach gpsd:

```powershell
Test-NetConnection 192.168.1.10 -Port 2947
```

To stop using gpsd, run `[Environment]::SetEnvironmentVariable('TAKX_AUTOCONFIG_GPSD', $null, 'User')`
and restart TAKX.

## Remove

Delete the jar from `plugins/`.

## Test

```bash
./test.sh && ./test_launch.sh && ./test_package.sh    # a JDK, openssl and python3; no TAKX
```

# TAKX Auto Configure

A TAKX plugin that points a client at your TAK server and gpsd at startup, without using the GUI.
Written for TAKX-CIV 5.8. Enrollment against a real server has not been verified yet.

## Build and install

```bash
./build.sh                    # needs a JDK 17 and an installed TAKX-CIV
sudo rm -f /opt/TAKX-CIV/plugins/plugin.autoconfig-*.jar    # an older version, if any
sudo cp build/plugin.autoconfig-0.4.0.jar /opt/TAKX-CIV/plugins/
```

## Start TAKX

```bash
./takx-launch.sh --server /path/to/enrollment-package.zip --gpsd 192.168.1.10:2947
```

It asks for your TAK username and password. Add `-- <TAKX arguments>` to pass more to TAKX, and
`--takx DIR` for another install. `--help` lists the options.

- **The package** is a TAK certificate-enrollment data package (`.zip` with a `.pref` file and a
  truststore). To use another route to the server, name that route's package.
- **Server connections are saved once per install,** and every project shares them. After the first
  successful enrollment, press Enter at the username.
- **An enrolled connection is left alone.** A changed password, truststore, address or port is not
  applied to it: remove the connection in TAKX first. The log warns when the address differs.
- **Two packages with different names make two connections.** For example, one package for the
  server's LAN address and one for its VPN address: naming the second adds it and enrolls again, and
  the first stays enabled. Disable the one you are not using in TAKX.
- **The password** is passed in the environment. The launcher saves it nowhere, but your own
  processes can read it while TAKX runs, and TAKX may cache it in its own credential store.
- **`--gpsd`** replaces whatever position source you picked in TAKX, for as long as it is given.

Without the launcher, the plugin reads `TAKX_AUTOCONFIG_SERVER`, `TAKX_AUTOCONFIG_USER`,
`TAKX_AUTOCONFIG_PASSWORD` and `TAKX_AUTOCONFIG_GPSD`. With none set it changes nothing.

## Remove

Delete the jar from `plugins/`.

## Test

```bash
./test.sh && ./test_launch.sh     # needs only a JDK, not TAKX
```

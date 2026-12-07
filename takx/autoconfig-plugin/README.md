# TAKX Auto Configure

A TAKX plugin that points a client at your TAK server and gpsd at startup, without using the GUI.
Written for TAKX-CIV 5.8, where enrollment, reconnecting after a restart and the gpsd position source
have been checked against a real TAK server. Switching between two addresses of one server has only
been checked against a test stand-in. TAKX-GOV and TAKX-MIL are untested.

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

Without the launcher, the plugin reads `TAKX_AUTOCONFIG_SERVER`, `TAKX_AUTOCONFIG_USER`,
`TAKX_AUTOCONFIG_PASSWORD` and `TAKX_AUTOCONFIG_GPSD`. With none set it changes nothing.

## Remove

Delete the jar from `plugins/`.

## Test

```bash
./test.sh && ./test_launch.sh && ./test_package.sh    # a JDK, openssl and python3; no TAKX
```

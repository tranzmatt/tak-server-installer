# TAKX Server Auto-Configure Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** TAKX starts already connected to the TAK server named by an enrollment package.

**Architecture:** Extend the existing plugin in `takx/autoconfig-plugin/`. A pure-Java reader parses the package; a small TAKX adapter adds the connection; a bash launcher collects credentials.

**Tech Stack:** Java 17 (JDK only for tests), TAKX 5.8 plugin API, bash.

**Spec:** `docs/superpowers/specs/2026-12-07-takx-autoconfig-server-design.md`

## Global Constraints
- Environment variables: `TAKX_AUTOCONFIG_SERVER` (zip path), `TAKX_AUTOCONFIG_USER`, `TAKX_AUTOCONFIG_PASSWORD`, `TAKX_AUTOCONFIG_GPSD` (existing).
- Never log or write to a file: password, truststore password, position. Log lines start `AUTOCONFIG`.
- Only `ssl` connect strings. Plugin version `0.4.0`. Package `local.takx.autoconfig`.
- Never commit anything under `takx/configs/`. Test fixtures are generated with fake values.
- `test.sh` needs only a JDK, not TAKX.
- Tests of a real enrollment are run by the user, who types the password.

## Review Focus
- Zip entry is `certs/...` but `caLocation0` says `cert/...` (true of the real packages): match the truststore by file name. (Task 1)
- Missing, unreadable or non-enrollment package: one clear log line, TAKX still starts, gpsd still applies. (Tasks 1, 2)
- No credentials on first start: no connection added, no dialog; an existing connection needs none. (Task 2)
- Wrong password leaves a connection that a later start would "reuse": the retry must re-apply the new credentials. (Task 2)
- Password with spaces, quotes, `$` or backslashes reaches TAKX unchanged. (Task 3)

---

### Task 1: Read the enrollment package

**Files:**
- Create: `takx/autoconfig-plugin/src/local/takx/autoconfig/ServerPackage.java`
- Create: `takx/autoconfig-plugin/test/local/takx/autoconfig/ServerPackageTest.java`
- Modify: `takx/autoconfig-plugin/test.sh` (compile and run both test classes)

**Interfaces:**
- Produces: `final class ServerPackage` with `static ServerPackage read(Path zip) throws IOException` and final fields `String name, host; int port; String caFileName, caPassword; byte[] caBytes`.

- [ ] **Step 1: Write failing tests** (plain `main`, same `ok` style as `GpsdTest`; build zips in a temp dir). Fixture: entry `certs/config.pref` with `cot_streams` keys `count=1`, `description0=Test (LAN)`, `connectString0=192.0.2.10:8089:ssl`, `caLocation0=cert/trust.p12`, `caPassword0=fake-pw`, `enrollForCertificateWithTrust0=true`, `useAuth0=true`; entry `certs/trust.p12` = bytes `{1,2,3}`.
  - `readsAnEnrollmentPackage`: name `Test (LAN)`, host `192.0.2.10`, port `8089`, caFileName `trust.p12`, caPassword `fake-pw`, caBytes `{1,2,3}`.
  - Each throws `IOException` whose message contains the quoted word: missing file (`not found`), no `.pref` (`pref`), protocol `tcp` (`ssl`), enroll flag false (`enrollment`), truststore entry absent (`truststore`).
  - `rejectsDoctype`: a pref with a `<!DOCTYPE>` throws `IOException`.
- [ ] **Step 2:** Run `./test.sh`. Expected: compile failure, `ServerPackage` missing.
- [ ] **Step 3: Implement** with `ZipFile` and the JDK DOM parser, `disallow-doctype-decl` on. Read connection index 0 only.
- [ ] **Step 4:** Run `./test.sh`. Expected: `all tests passed` for both classes.
- [ ] **Step 5:** Commit `takx autoconfig: read TAK enrollment packages`.

### Task 2: Add the connection in TAKX

**Files:**
- Create: `takx/autoconfig-plugin/src/local/takx/autoconfig/ServerSetup.java`
- Modify: `takx/autoconfig-plugin/src/local/takx/autoconfig/AutoConfigPlugin.java`, `takx/autoconfig-plugin/build.sh` (version)

**Interfaces:**
- Consumes: `ServerPackage.read(Path)`.
- Produces: `ServerSetup(ITakServerConnectionManager, ISslCertificateManager)`, `void apply(ServerPackage, String user, String password)` (user/password may be null).
- TAKX API: `gov.tak.api.comms.takserver.ITakServerConnectionManager` (`findConnectionByName`, `addTakServerConnection`, `updateTakServerConnection`); `gov.tak.api.comms.security.ISslCertificateManager` (`createCert(String, byte[])`, `enrollForClientCertificate(config)`); `gov.tak.api.comms.commo.StreamingConnectionConfiguration(UUID)`.

- [ ] **Step 1: Implement `apply`.** Existing connection and no credentials: enable it, nothing else. No connection and no credentials: log and return. Otherwise store the CA with `createCert`, then set display name, enabled, `setUri("ssl", host, port)`, CA file name and password, `setEnrollForClientCert(true)`, `setUseAuthentication(true)`, username, password; add, or update the existing id. A new id is `UUID.randomUUID()`.
- [ ] **Step 2: Wire it** in `start()`: inject both managers; run server setup on the same delayed timer as gpsd; server and gpsd each have their own try/catch.
- [ ] **Step 3: Build and run on a scratch copy** of CIV with an empty `user.home`: `xvfb-run -a ./TAKXConsole -J-Duser.home=DIR -headless -create`. Run with no credentials. Expected log: `AUTOCONFIG` "no credentials", no connection, no exception.
- [ ] **Step 4: User runs enrollment** on the scratch copy against `tachikoma-lan.zip` (issues a real certificate). Expected: connected on 8089, and `grep` of the logs finds no password.
  - If adding alone does not enroll, call `enrollForClientCertificate(config)` before adding.
  - `TakServerConnectionImporter` sets no CA when enrolling; if enrollment fails on trust, report the exact error and stop.
- [ ] **Step 5: Reopen the project** without credentials: one connection, connected. Then wrong password on a new project followed by the right one: connects.
- [ ] **Step 6:** Commit `takx autoconfig: add the TAK server from an enrollment package`.

### Task 3: Launcher, docs, CI

**Files:**
- Create: `takx/autoconfig-plugin/takx-launch.sh`, `takx/autoconfig-plugin/test_launch.sh`, `takx/autoconfig-plugin/README.md`, `.github/ci/test_takx_autoconfig.sh`
- Modify: `.github/workflows/pr-checks.yml` (new job, and add it to `checks-ok`)

**Interfaces:**
- Produces: `takx-launch.sh [--takx DIR] [--server ZIP] [--gpsd HOST[:PORT]] [-- TAKX args...]`, default DIR `/opt/TAKX-CIV`, runs `DIR/TAKXConsole`.

- [ ] **Step 1: Write failing `test_launch.sh`** with a fake `TAKXConsole` that dumps its env and args. Assert: the four variables arrive; user `alice` and password `a b "c" $d \e` piped on stdin arrive unchanged; `--server` path is made absolute; empty username leaves user and password unset; missing zip exits non-zero without starting TAKX; the password is not in the launcher's output.
- [ ] **Step 2:** Run it. Expected: FAIL, launcher missing.
- [ ] **Step 3: Implement** with `read -r` / `IFS= read -rs`, `export`, `exec`. Prompt only with `--server`.
- [ ] **Step 4:** Run `./test_launch.sh`. Expected: all pass.
- [ ] **Step 5:** README: build, copy jar to `plugins/`, launch, remove; note per-project enrollment and that the environment is readable by your own processes.
- [ ] **Step 6:** CI wrapper runs `test.sh` and `test_launch.sh`; run `bash .github/ci/static_checks.sh`. Expected: pass.
- [ ] **Step 7:** Commit `takx autoconfig: launcher, docs and CI check` (includes the existing gpsd sources not yet committed).

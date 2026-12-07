package local.takx.autoconfig;

import java.net.URI;

/** What to do with the connection, which decides whether the server issues a certificate. */
public class ServerActionTest {
    private static int failures;

    public static void main(String[] args) throws Exception {
        //     exists, enrolled, credentials
        expect(false, false, true, ServerAction.ADD);
        expect(false, false, false, ServerAction.SKIP);    // no dialog, nothing half made
        expect(true, false, true, ServerAction.UPDATE);    // retry after a wrong password
        expect(true, false, false, ServerAction.REUSE);
        expect(true, true, true, ServerAction.REUSE);      // never enroll a second time
        expect(true, true, false, ServerAction.REUSE);
        check("blank user", !ServerAction.haveCredentials(" ", "x"));
        check("no password", !ServerAction.haveCredentials("a", ""));
        check("unset", !ServerAction.haveCredentials(null, null));
        check("both", ServerAction.haveCredentials("a", " "));
        // A slow start must not look like "no such connection".
        int[] polls = {0};
        check("waits for the saved connections", ServerAction.await(() -> ++polls[0] >= 3, 1000, 1) && polls[0] == 3);
        check("gives up after the timeout", !ServerAction.await(() -> false, 20, 5));

        URI saved = URI.create("ssl://192.0.2.10:8089");
        check("a good connection needs no warning", ServerAction.reuseWarning(true, saved, "192.0.2.10", 8089) == null);
        check("no certificate is said so",
                has(ServerAction.reuseWarning(false, saved, "192.0.2.10", 8089), "no client certificate"));
        check("another address is said so",
                has(ServerAction.reuseWarning(true, saved, "192.0.2.99", 8089), "192.0.2.10:8089"));
        check("another port is said so",
                has(ServerAction.reuseWarning(true, saved, "192.0.2.10", 8090), "192.0.2.10:8089"));
        int[] undone = {0};
        ServerAction.orUndo(() -> { }, () -> undone[0]++);
        check("success is not undone", undone[0] == 0);
        try {
            ServerAction.orUndo(() -> {
                throw new java.io.IOException("boom");
            }, () -> undone[0]++);
            check("the failure is passed on", false);
        } catch (java.io.IOException e) {
            check("the failure is passed on", "boom".equals(e.getMessage()));
        }
        check("a half-made connection is removed", undone[0] == 1);
        // One server reached two ways: same truststore, different names.
        String lan = ServerAction.fingerprint(new byte[]{1, 2, 3});
        check("same truststore, same fingerprint", lan.equals(ServerAction.fingerprint(new byte[]{1, 2, 3})));
        check("other truststore, other fingerprint", !lan.equals(ServerAction.fingerprint(new byte[]{4})));
        check("the other address is switched off", ServerAction.isOtherAddress("A (LAN)", lan, true, "A (VPN)", lan));
        check("the chosen one stays on", !ServerAction.isOtherAddress("A (VPN)", lan, true, "A (VPN)", lan));
        check("another server stays on", !ServerAction.isOtherAddress("B", "ffff", true, "A (VPN)", lan));
        check("one added by hand stays on", !ServerAction.isOtherAddress("C", "", true, "A (VPN)", lan));
        check("one already off is left", !ServerAction.isOtherAddress("A (LAN)", lan, false, "A (VPN)", lan));
        if (failures > 0) {
            System.out.println(failures + " FAILED");
            System.exit(1);
        }
        System.out.println("all tests passed");
    }

    private static boolean has(String text, String part) {
        return text != null && text.contains(part);
    }

    private static void expect(boolean exists, boolean enrolled, boolean credentials, ServerAction wanted) {
        ServerAction got = ServerAction.decide(exists, enrolled, credentials);
        check("exists=" + exists + " enrolled=" + enrolled + " credentials=" + credentials + " -> " + wanted
                + " (got " + got + ")", got == wanted);
    }

    private static void check(String name, boolean ok) {
        System.out.println((ok ? "ok   " : "FAIL ") + name);
        if (!ok) {
            failures++;
        }
    }
}

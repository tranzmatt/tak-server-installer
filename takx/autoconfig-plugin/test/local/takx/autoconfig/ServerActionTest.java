package local.takx.autoconfig;

/** What to do with the connection, which decides whether the server issues a certificate. */
public class ServerActionTest {
    private static int failures;

    public static void main(String[] args) {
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
        if (failures > 0) {
            System.out.println(failures + " FAILED");
            System.exit(1);
        }
        System.out.println("all tests passed");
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

package local.takx.autoconfig;

import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/** Tests of the enrollment package reader. Addresses and passwords are made up. */
public class ServerPackageTest {
    private static final byte[] CA = {1, 2, 3};
    private static int failures;
    private static Path dir;

    public static void main(String[] args) throws Exception {
        dir = Files.createTempDirectory("pkg");
        run("reads an enrollment package", () -> {
            // The real packages say cert/ in the preference and certs/ in the zip.
            ServerPackage p = ServerPackage.read(zip(pref("192.0.2.10:8089:ssl", "true"), true));
            equal("Test (LAN)", p.name);
            equal("192.0.2.10", p.host);
            equal(8089, p.port);
            equal("trust.p12", p.caFileName);
            equal("fake-pw", p.caPassword);
            check(Arrays.equals(CA, p.caBytes), "truststore bytes");
        });
        run("a missing file is reported", () -> rejects(dir.resolve("nope.zip"), "not found"));
        run("a zip without a pref file is reported", () -> rejects(zip(null, true), "pref"));
        run("only ssl is accepted", () -> rejects(zip(pref("192.0.2.10:8087:tcp", "true"), true), "ssl"));
        run("a package without enrollment is reported",
                () -> rejects(zip(pref("192.0.2.10:8089:ssl", "false"), true), "enrollment"));
        run("a missing truststore is reported",
                () -> rejects(zip(pref("192.0.2.10:8089:ssl", "true"), false), "truststore"));
        run("a bad port is reported", () -> rejects(zip(pref("192.0.2.10:x:ssl", "true"), true), "address"));
        run("a doctype is refused", () -> rejects(zip(
                pref("192.0.2.10:8089:ssl", "true").replace("<preferences>", "<!DOCTYPE preferences><preferences>"),
                true), "pref"));
        if (failures > 0) {
            System.out.println(failures + " FAILED");
            System.exit(1);
        }
        System.out.println("all tests passed");
    }

    private static String pref(String connect, String enroll) {
        return "<?xml version='1.0' encoding='ASCII' standalone='yes'?>\n<preferences>"
                + "<preference version=\"1\" name=\"cot_streams\">"
                + entry("count", "1") + entry("description0", "Test (LAN)") + entry("connectString0", connect)
                + entry("caLocation0", "cert/trust.p12") + entry("caPassword0", "fake-pw")
                + entry("enrollForCertificateWithTrust0", enroll) + entry("useAuth0", "true")
                + "</preference></preferences>";
    }

    private static String entry(String key, String value) {
        return "<entry key=\"" + key + "\" class=\"class java.lang.String\">" + value + "</entry>";
    }

    private static Path zip(String pref, boolean withCa) throws IOException {
        Path path = Files.createTempFile(dir, "p", ".zip");
        try (OutputStream out = Files.newOutputStream(path); ZipOutputStream zip = new ZipOutputStream(out)) {
            if (pref != null) {
                zip.putNextEntry(new ZipEntry("certs/config.pref"));
                zip.write(pref.getBytes(StandardCharsets.UTF_8));
            }
            if (withCa) {
                zip.putNextEntry(new ZipEntry("certs/trust.p12"));
                zip.write(CA);
            }
        }
        return path;
    }

    private static void rejects(Path zip, String word) {
        try {
            ServerPackage.read(zip);
            check(false, "accepted");
        } catch (IOException e) {
            check(e.getMessage().contains(word), "message was: " + e.getMessage());
        }
    }

    private interface Body {
        void run() throws Exception;
    }

    private static void run(String name, Body body) {
        try {
            body.run();
            System.out.println("ok   " + name);
        } catch (Throwable t) {
            failures++;
            System.out.println("FAIL " + name + ": " + t.getMessage());
        }
    }

    private static void check(boolean condition, String what) {
        if (!condition) {
            throw new AssertionError(what);
        }
    }

    private static void equal(Object expected, Object actual) {
        check(expected.equals(actual), "expected " + expected + " but was " + actual);
    }
}

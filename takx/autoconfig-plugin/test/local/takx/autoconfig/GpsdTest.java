package local.takx.autoconfig;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintWriter;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/** Tests of the gpsd parts, which need no TAKX jars. Coordinates are made up. */
public class GpsdTest {
    private static final String FIX = "{\"class\":\"TPV\",\"device\":\"/dev/x\",\"mode\":3,\"lat\":10.5,"
            + "\"lon\":-20.25,\"altHAE\":123.5,\"altMSL\":150.0,\"eph\":4.5,\"epv\":7.0,\"speed\":1.5,\"track\":90.0}";
    private static final String NO_FIX = "{\"class\":\"TPV\",\"device\":\"/dev/x\",\"mode\":1}";
    private static int failures;

    public static void main(String[] args) throws Exception {
        run("a 3D TPV report becomes a fix", () -> {
            Gpsd.Fix f = Gpsd.parseFix(FIX);
            check(f != null, "no fix");
            equal(10.5, f.latitude);
            equal(-20.25, f.longitude);
            equal(123.5, f.altitudeHae);
            equal(4.5, f.horizontalError);
            equal(7.0, f.verticalError);
            equal(1.5, f.speed);
            equal(90.0, f.track);
        });
        run("fields gpsd leaves out are NaN", () -> {
            Gpsd.Fix f = Gpsd.parseFix("{\"class\":\"TPV\",\"mode\":2,\"lat\":1.0,\"lon\":2.0,\"altMSL\":9.0}");
            check(f != null, "no fix");
            equal(Double.NaN, f.altitudeHae);
            equal(Double.NaN, f.horizontalError);
            equal(Double.NaN, f.speed);
        });
        run("horizontal error falls back to the larger of epx and epy", () ->
                equal(8.0, Gpsd.parseFix("{\"class\":\"TPV\",\"mode\":3,\"lat\":1,\"lon\":2,\"epx\":3,\"epy\":8}")
                        .horizontalError));
        run("reports without a position are not fixes", () -> {
            check(Gpsd.parseFix(NO_FIX) == null, "mode 1");
            check(Gpsd.parseFix("{\"class\":\"TPV\",\"mode\":1,\"lat\":1,\"lon\":2}") == null, "mode 1 with position");
            check(Gpsd.parseFix("{\"class\":\"TPV\",\"mode\":3,\"lat\":1}") == null, "no lon");
            check(Gpsd.parseFix("{\"class\":\"SKY\",\"mode\":3,\"lat\":1,\"lon\":2}") == null, "SKY");
            check(Gpsd.parseFix("garbage") == null, "garbage");
        });
        run("address is host with an optional port", () -> {
            equal("a.example:2947", Gpsd.Address.parse(" a.example ").toString());
            equal("10.0.0.1:1234", Gpsd.Address.parse("10.0.0.1:1234").toString());
            for (String bad : new String[]{"", ":5", "h:x", "h:0", "h:70000"}) {
                try {
                    Gpsd.Address.parse(bad);
                    check(false, "accepted '" + bad + "'");
                } catch (IllegalArgumentException expected) {
                    // wanted
                }
            }
        });
        run("client asks gpsd to watch and delivers fixes", () -> {
            try (Fake fake = new Fake()) {
                fake.accept();
                check(fake.request().startsWith("?WATCH={\"enable\":true,\"json\":true}"), "watch request");
                fake.send(NO_FIX);
                fake.send(FIX);
                equal("fix 10.5", fake.event());
            }
        });
        run("client reports a lost fix once when only no-fix reports arrive", () -> {
            try (Fake fake = new Fake()) {
                fake.accept();
                fake.send(FIX);
                equal("fix 10.5", fake.event());
                for (int i = 0; i < 12; i++) {
                    Thread.sleep(50);
                    fake.send(NO_FIX);
                }
                equal("lost", fake.event());
                check(fake.events.poll(300, TimeUnit.MILLISECONDS) == null, "reported twice");
            }
        });
        run("client reconnects after gpsd drops or goes silent", () -> {
            try (Fake fake = new Fake()) {
                fake.accept();
                fake.send(FIX);
                equal("fix 10.5", fake.event());
                fake.drop();
                equal("lost", fake.event());
                fake.accept();
                fake.send(FIX);
                equal("fix 10.5", fake.event());
                equal("lost", fake.event());    // silent for longer than the stale time
                fake.accept();
            }
        });
        run("stop closes the connection and ends the thread", () -> {
            try (Fake fake = new Fake()) {
                fake.accept();
                fake.request();
                fake.client.stop();
                check(fake.in.readLine() == null, "socket still open");
                fake.client.join(2000);
                check(!fake.client.isRunning(), "thread alive");
            }
        });
        System.out.println(failures == 0 ? "all tests passed" : failures + " FAILED");
        System.exit(failures == 0 ? 0 : 1);
    }

    /** A gpsd stand-in with a client pointed at it. */
    private static final class Fake implements AutoCloseable {
        private static final int STALE_MS = 400;
        final ServerSocket server = new ServerSocket(0);
        final BlockingQueue<String> events = new LinkedBlockingQueue<>();
        final GpsdClient client;
        Socket socket;
        BufferedReader in;
        PrintWriter out;

        Fake() throws Exception {
            server.setSoTimeout(3000);
            client = new GpsdClient(Gpsd.Address.parse("127.0.0.1:" + server.getLocalPort()), STALE_MS, 50,
                    new GpsdClient.Listener() {
                        public void onFix(Gpsd.Fix fix) {
                            events.add("fix " + fix.latitude);
                        }

                        public void onLost(String reason) {
                            events.add("lost");
                        }
                    });
            client.start();
        }

        void accept() throws Exception {
            socket = server.accept();
            socket.setSoTimeout(3000);
            in = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
            out = new PrintWriter(socket.getOutputStream(), true, StandardCharsets.US_ASCII);
        }

        String request() throws Exception {
            return in.readLine();
        }

        void send(String line) {
            out.println(line);
        }

        void drop() throws Exception {
            socket.close();
        }

        String event() throws Exception {
            return String.valueOf(events.poll(3, TimeUnit.SECONDS));
        }

        public void close() throws Exception {
            client.stop();
            if (socket != null) {
                socket.close();
            }
            server.close();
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
            System.out.println("FAIL " + name + ": " + t);
        }
    }

    private static void check(boolean condition, String message) {
        if (!condition) {
            throw new AssertionError(message);
        }
    }

    private static void equal(Object expected, Object actual) {
        check(expected.equals(actual), "expected " + expected + " got " + actual);
    }
}

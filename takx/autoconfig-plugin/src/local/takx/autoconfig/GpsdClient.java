package local.takx.autoconfig;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;

/**
 * Reads fixes from gpsd on a background thread, reconnecting until stopped.
 * The listener hears onLost once each time fixes stop: connection failure, silence, or only no-fix reports.
 */
final class GpsdClient {
    interface Listener {
        void onFix(Gpsd.Fix fix);

        void onLost(String reason);
    }

    private static final byte[] WATCH = "?WATCH={\"enable\":true,\"json\":true}\n"
            .getBytes(StandardCharsets.US_ASCII);

    private final Gpsd.Address address;
    private final int staleMs;
    private final int retryMs;
    private final Listener listener;
    private final Thread thread;
    private volatile boolean stopped;
    private volatile Socket socket;
    /* Used by the reading thread only. */
    private boolean lost;
    private long lastFixNanos;

    GpsdClient(Gpsd.Address address, int staleMs, int retryMs, Listener listener) {
        this.address = address;
        this.staleMs = staleMs;
        this.retryMs = retryMs;
        this.listener = listener;
        thread = new Thread(this::run, "autoconfig-gpsd");
        thread.setDaemon(true);
    }

    void start() {
        thread.start();
    }

    void stop() {
        stopped = true;
        close(socket);
        thread.interrupt();
    }

    void join(long ms) throws InterruptedException {
        thread.join(ms);
    }

    boolean isRunning() {
        return thread.isAlive();
    }

    private void run() {
        while (!stopped) {
            try {
                read();
                lose("gpsd closed the connection");
            } catch (IOException e) {
                lose(e.toString());
            }
            try {
                Thread.sleep(retryMs);
            } catch (InterruptedException e) {
                return;
            }
        }
    }

    private void read() throws IOException {
        try (Socket s = new Socket()) {
            socket = s;
            if (stopped) {
                return;
            }
            s.connect(new InetSocketAddress(address.host, address.port), staleMs);
            s.setSoTimeout(staleMs);
            OutputStream out = s.getOutputStream();
            out.write(WATCH);
            out.flush();
            BufferedReader in = new BufferedReader(
                    new InputStreamReader(s.getInputStream(), StandardCharsets.US_ASCII));
            lastFixNanos = System.nanoTime();
            for (String line = in.readLine(); line != null && !stopped; line = in.readLine()) {
                Gpsd.Fix fix = Gpsd.parseFix(line);
                if (fix != null) {
                    lastFixNanos = System.nanoTime();
                    lost = false;
                    listener.onFix(fix);
                } else if (System.nanoTime() - lastFixNanos > TimeUnit.MILLISECONDS.toNanos(staleMs)) {
                    lose("no fix from gpsd");
                }
            }
        }
    }

    private void lose(String reason) {
        if (!lost && !stopped) {
            lost = true;
            listener.onLost(reason);
        }
    }

    private static void close(Socket s) {
        if (s != null) {
            try {
                s.close();
            } catch (IOException ignored) {
                // closing is only to unblock the reader
            }
        }
    }
}

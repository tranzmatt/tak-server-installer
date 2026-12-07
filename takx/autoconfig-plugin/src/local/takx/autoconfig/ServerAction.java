package local.takx.autoconfig;

import java.io.IOException;
import java.net.URI;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.function.BooleanSupplier;

/** What to do about the server connection. Needs no TAKX, so it can be tested. */
enum ServerAction {
    ADD, UPDATE, REUSE, SKIP;

    static ServerAction decide(boolean exists, boolean enrolled, boolean haveCredentials) {
        if (!exists) {
            return haveCredentials ? ADD : SKIP;
        }
        // Updating an enrolled connection would make TAKX enroll again and the server issue another certificate.
        return !enrolled && haveCredentials ? UPDATE : REUSE;
    }

    static boolean haveCredentials(String user, String password) {
        return user != null && !user.isBlank() && password != null && !password.isEmpty();
    }

    static String fingerprint(byte[] truststore) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(truststore));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);    // every Java has SHA-256
        }
    }

    static boolean isOtherAddress(String name, String mark, boolean enabled, String chosenName, String chosenMark) {
        return enabled && !name.equals(chosenName) && chosenMark.equals(mark);
    }

    interface Step {
        void run() throws IOException;
    }

    static void orUndo(Step step, Runnable undo) throws IOException {
        try {
            step.run();
        } catch (IOException | RuntimeException e) {
            undo.run();
            throw e;
        }
    }

    static boolean await(BooleanSupplier ready, long timeoutMs, long pollMs) throws InterruptedException {
        long deadline = System.nanoTime() + timeoutMs * 1_000_000;
        while (!ready.getAsBoolean()) {
            if (System.nanoTime() >= deadline) {
                return false;
            }
            Thread.sleep(pollMs);
        }
        return true;
    }

    static String reuseWarning(boolean enrolled, URI saved, String host, int port) {
        if (!enrolled) {
            return "has no client certificate yet; start again with your username and password";
        }
        if (saved != null && (!host.equals(saved.getHost()) || port != saved.getPort())) {
            return "is saved with " + saved.getHost() + ":" + saved.getPort() + ", not the package's " + host + ":"
                    + port + "; remove it in TAKX to apply the new address";
        }
        return null;
    }
}

package local.takx.autoconfig;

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
}

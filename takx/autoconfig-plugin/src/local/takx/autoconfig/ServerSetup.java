package local.takx.autoconfig;

import gov.tak.api.comms.commo.StreamingConnectionConfiguration;
import gov.tak.api.comms.takserver.ITakServerConnection;
import gov.tak.api.comms.takserver.ITakServerConnectionManager;
import gov.takx.platform.preferences.PreferenceEntry;
import gov.takx.platform.preferences.PreferencesNode;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.UUID;

/** Adds the TAK server of an enrollment package. Passwords are never logged. */
class ServerSetup {
    private static final Logger logger = LoggerFactory.getLogger(ServerSetup.class);

    private final ITakServerConnectionManager connections;

    private static final int RESTORE_TIMEOUT_MS = 120_000;
    /* Kept with each connection: which package truststore it came from. */
    private static final String MARK = "autoconfigTruststore";

    ServerSetup(ITakServerConnectionManager connections) {
        this.connections = connections;
    }

    /* Blocks while TAKX enrolls, so call it off the Swing thread. */
    void apply(ServerPackage server, String user, String password) throws IOException, InterruptedException {
        // TAKX restores saved connections in the background. Looking before it is done would add a duplicate.
        if (!ServerAction.await(this::restored, RESTORE_TIMEOUT_MS, 500)) {
            logger.error("AUTOCONFIG TAKX has not restored its saved connections, so '{}' was left alone", server.name);
            return;
        }
        ITakServerConnection existing = connections.findConnectionByName(server.name);
        ServerAction action = ServerAction.decide(existing != null, existing != null && enrolled(existing),
                ServerAction.haveCredentials(user, password));
        switch (action) {
            case SKIP -> logger.warn("AUTOCONFIG no credentials, so '{}' was not added", server.name);
            case REUSE -> {
                if (!existing.getConnectionConfig().isEnabled()) {
                    setEnabled(existing, true);
                }
                String warning = ServerAction.reuseWarning(enrolled(existing), existing.getUri(), server.host, server.port);
                if (warning == null) {
                    logger.info("AUTOCONFIG '{}' is already set up", server.name);
                } else {
                    logger.warn("AUTOCONFIG '{}' {}", server.name, warning);
                }
            }
            case ADD, UPDATE -> {
                if (action == ServerAction.ADD) {
                    UUID id = UUID.randomUUID();
                    // A new configuration writes itself into the project as it is built, so take it out on failure.
                    ServerAction.orUndo(
                            () -> connections.addTakServerConnection(configuration(id, server, user, password)),
                            () -> forget(id));
                } else {
                    connections.updateTakServerConnection(existing.getId(),
                            configuration(existing.getId(), server, user, password));
                }
                report(server);
            }
        }
        useOnly(server);
    }

    /* The same server under another address is switched off, but only once this one can connect. */
    private void useOnly(ServerPackage server) {
        ITakServerConnection chosen = connections.findConnectionByName(server.name);
        if (chosen == null) {
            return;
        }
        String mark = ServerAction.fingerprint(server.caBytes);
        StreamingConnectionConfiguration config = chosen.getConnectionConfig();
        if (!mark.equals(config.get(MARK, ""))) {
            config.put(MARK, mark);
            connections.updateTakServerConnection(chosen.getId(), config);    // saves it; nothing reconnects
        }
        if (!enrolled(chosen)) {
            return;
        }
        for (ITakServerConnection other : List.copyOf(connections.getTakServerConnections(false))) {
            StreamingConnectionConfiguration saved = other.getConnectionConfig();
            if (ServerAction.isOtherAddress(other.getDisplayName(), saved.get(MARK, ""), saved.isEnabled(),
                    server.name, mark)) {
                setEnabled(other, false);
                logger.info("AUTOCONFIG switched off '{}', the same server under another address",
                        other.getDisplayName());
            }
        }
    }

    private void setEnabled(ITakServerConnection connection, boolean enabled) {
        // A copy: TAKX acts only if the new config differs from the one it holds.
        StreamingConnectionConfiguration copy =
                new StreamingConnectionConfiguration((PreferencesNode) connection.getConnectionConfig());
        copy.setEnabled(enabled);
        connections.updateTakServerConnection(connection.getId(), copy);
    }

    private StreamingConnectionConfiguration configuration(UUID id, ServerPackage server, String user,
                                                           String password) throws IOException {
        StreamingConnectionConfiguration config = new StreamingConnectionConfiguration(id);
        config.setDisplayName(server.name);
        config.setEnabled(true);
        config.setUri("ssl", server.host, server.port);
        setCertificateAuthority(config, server);
        config.setEnrollForClientCert(true);
        config.setUseAuthentication(true);
        config.setUsername(user);
        config.setPassword(password);
        config.put(MARK, ServerAction.fingerprint(server.caBytes));
        return config;
    }

    private void forget(UUID id) {
        if (connections.findConnectionByUuid(id) == null) {
            PreferenceEntry.COMMON_COMMO_TAK_SERVERS_NODE.node().removeChildNode(id.toString());
        }
    }

    private boolean restored() {
        return PreferenceEntry.COMMON_COMMO_TAK_SERVERS_NODE.node().childrenNames().stream()
                .allMatch(id -> connections.findConnectionByUuid(UUID.fromString(id)) != null);
    }

    /* Given a path, TAKX copies the file into its own certificate folder. The prefix keeps it from
       picking up a certificate of the same name that is already there. */
    private static void setCertificateAuthority(StreamingConnectionConfiguration config, ServerPackage server)
            throws IOException {
        Path folder = Files.createTempDirectory("autoconfig");
        Path file = folder.resolve("autoconfig-" + server.caFileName);
        try {
            Files.write(file, server.caBytes);
            config.setCertificateAuthority(file.toString(), server.caPassword);
        } finally {
            Files.deleteIfExists(file);
            Files.deleteIfExists(folder);
        }
    }

    /* TAKX handles its own enrollment errors, so look at what it left behind. */
    private void report(ServerPackage server) {
        ITakServerConnection added = connections.findConnectionByName(server.name);
        if (added != null && enrolled(added)) {
            logger.info("AUTOCONFIG added '{}' at {}:{} and enrolled", server.name, server.host, server.port);
        } else {
            logger.error("AUTOCONFIG '{}' has no client certificate; check the username, password and port 8446",
                    server.name);
        }
    }

    private static boolean enrolled(ITakServerConnection connection) {
        String certificate = connection.getConnectionConfig().getCertificateFileName();
        return certificate != null && !certificate.isEmpty();
    }
}

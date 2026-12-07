package local.takx.autoconfig;

import gov.tak.api.comms.commo.StreamingConnectionConfiguration;
import gov.tak.api.comms.takserver.ITakServerConnection;
import gov.tak.api.comms.takserver.ITakServerConnectionManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.UUID;

/** Adds the TAK server of an enrollment package. Passwords are never logged. */
class ServerSetup {
    private static final Logger logger = LoggerFactory.getLogger(ServerSetup.class);

    private final ITakServerConnectionManager connections;

    ServerSetup(ITakServerConnectionManager connections) {
        this.connections = connections;
    }

    /* Blocks while TAKX enrolls, so call it off the Swing thread. */
    void apply(ServerPackage server, String user, String password) throws IOException {
        ITakServerConnection existing = connections.findConnectionByName(server.name);
        ServerAction action = ServerAction.decide(existing != null, existing != null && enrolled(existing),
                ServerAction.haveCredentials(user, password));
        switch (action) {
            case SKIP -> logger.warn("AUTOCONFIG no credentials, so '{}' was not added", server.name);
            case REUSE -> {
                StreamingConnectionConfiguration config = existing.getConnectionConfig();
                if (!config.isEnabled()) {
                    config.setEnabled(true);
                    connections.updateTakServerConnection(existing.getId(), config);
                }
                logger.info("AUTOCONFIG '{}' is already set up", server.name);
            }
            case ADD, UPDATE -> {
                StreamingConnectionConfiguration config = configuration(
                        existing == null ? UUID.randomUUID() : existing.getId(), server, user, password);
                if (action == ServerAction.ADD) {
                    connections.addTakServerConnection(config);
                } else {
                    connections.updateTakServerConnection(existing.getId(), config);
                }
                report(server);
            }
        }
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
        return config;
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

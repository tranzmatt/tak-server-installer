package local.takx.autoconfig;

import gov.tak.api.comms.takserver.ITakServerConnectionManager;
import gov.tak.api.location.ILocationProviderManager;
import gov.takx.api.plugin.annotations.AppPlugin;
import gov.takx.api.plugin.annotations.PluginDescriptor;
import gov.takx.api.plugin.annotations.PluginSpecification;
import gov.takx.api.plugin.app.AAppPlugin;
import gov.takx.api.plugin.app.IAppPluginManager;
import gov.takx.api.plugin.support.SupportedPlatformVersion;
import jakarta.inject.Inject;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import javax.swing.Timer;
import java.io.IOException;
import java.nio.file.Path;

/**
 * Configures TAKX at startup from environment variables.
 * TAKX_AUTOCONFIG_GPSD=host[:port] makes that gpsd this device's position source.
 * TAKX_AUTOCONFIG_SERVER=package.zip adds the TAK server of that enrollment package, enrolling with
 * TAKX_AUTOCONFIG_USER and TAKX_AUTOCONFIG_PASSWORD.
 */
@AppPlugin(
        spec = @PluginSpecification(
                family = "local.takx.autoconfig",
                type = "Auto Configure",
                version = "0.4.0",
                iconPath = "",
                minimumSupportedVersion = SupportedPlatformVersion.V5_0),
        descriptor = @PluginDescriptor(
                name = "Auto Configure",
                description = "Configures TAKX at startup",
                longDescription = "Configures TAKX at startup"),
        autoStartMode = IAppPluginManager.AutoStartMode.background)
public class AutoConfigPlugin extends AAppPlugin {
    private static final Logger logger = LoggerFactory.getLogger(AutoConfigPlugin.class);
    /* TAKX restores its own choice of location source during startup, so select ours after that. */
    private static final int APPLY_DELAY_MS = 10_000;

    private final ILocationProviderManager locations;
    private final ITakServerConnectionManager connections;
    private GpsdLocationProvider gpsd;

    @Inject
    public AutoConfigPlugin(ILocationProviderManager locations, ITakServerConnectionManager connections) {
        this.locations = locations;
        this.connections = connections;
    }

    @Override
    public void start() {
        startServer();
        startGpsd();
    }

    private void startServer() {
        String path = System.getenv("TAKX_AUTOCONFIG_SERVER");
        if (path == null || path.isBlank()) {
            logger.info("AUTOCONFIG TAKX_AUTOCONFIG_SERVER is not set; leaving server connections alone");
            return;
        }
        once(APPLY_DELAY_MS, () -> {
            Thread worker = new Thread(() -> addServer(path), "autoconfig-server");
            worker.setDaemon(true);
            worker.start();
        });
    }

    private void addServer(String path) {
        try {
            new ServerSetup(connections).apply(ServerPackage.read(Path.of(path)),
                    System.getenv("TAKX_AUTOCONFIG_USER"), System.getenv("TAKX_AUTOCONFIG_PASSWORD"));
        } catch (IOException e) {
            logger.error("AUTOCONFIG could not set up the server from '{}': {}", path, e.getMessage());
        } catch (Exception e) {
            logger.error("AUTOCONFIG could not set up the server from '{}'", path, e);
        }
    }

    private void startGpsd() {
        String address = System.getenv("TAKX_AUTOCONFIG_GPSD");
        if (address == null || address.isBlank()) {
            logger.info("AUTOCONFIG TAKX_AUTOCONFIG_GPSD is not set; leaving the location source alone");
            return;
        }
        try {
            gpsd = new GpsdLocationProvider(Gpsd.Address.parse(address));
            locations.registerLocationProvider(gpsd);
            once(APPLY_DELAY_MS, this::select);
        } catch (Exception e) {
            logger.error("AUTOCONFIG could not set up gpsd from '{}'", address, e);
        }
    }

    private static void once(int delayMs, Runnable task) {
        Timer timer = new Timer(delayMs, e -> task.run());
        timer.setRepeats(false);
        timer.start();
    }

    private void select() {
        try {
            locations.setActiveLocationProvider(GpsdLocationProvider.KEY);
            logger.info("AUTOCONFIG location source is now {}", gpsd.getDisplayName());
        } catch (RuntimeException e) {
            logger.error("AUTOCONFIG could not select {}", gpsd.getDisplayName(), e);
        }
    }

    @Override
    public void stop() {
    }

    @Override
    public void shutdown() {
        if (gpsd != null) {
            locations.unregisterLocationProvider(gpsd);
            gpsd = null;
        }
    }
}

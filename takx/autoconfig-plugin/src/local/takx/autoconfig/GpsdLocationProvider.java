package local.takx.autoconfig;

import gov.tak.api.engine.map.coords.IGeoPoint;
import gov.tak.api.location.ALocationProvider;
import gov.tak.api.location.ILocationProviderConfiguration;
import gov.tak.api.maps.coords.GeoPoint;
import gov.tak.api.maps.coords.GeoPointMetaData;
import gov.takx.api.annotation.PseudoBean;
import gov.takx.api.event.location.ConnectionStateChanged.ConnectionState;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * This device's position, read from gpsd.
 * PseudoBean makes TAKX inject the event hooks that ALocationProvider fires through.
 * Positions are never logged.
 */
@PseudoBean
class GpsdLocationProvider extends ALocationProvider<GpsdLocationProvider.Configuration> {
    static final String KEY = "local.takx.autoconfig.gpsd";
    private static final Logger logger = LoggerFactory.getLogger(GpsdLocationProvider.class);
    private static final int STALE_MS = 10_000;
    private static final int RETRY_MS = 5_000;

    private final Gpsd.Address address;
    private volatile GeoPointMetaData current;
    private GpsdClient client;

    GpsdLocationProvider(Gpsd.Address address) {
        super(KEY, "GPSd " + address, false, new Configuration(address.toString()));
        this.address = address;
    }

    @Override
    protected void onStart() {
        client = new GpsdClient(address, STALE_MS, RETRY_MS, new GpsdClient.Listener() {
            private boolean connected;

            @Override
            public void onFix(Gpsd.Fix fix) {
                if (!connected) {
                    connected = true;
                    logger.info("AUTOCONFIG gpsd {} has a fix", address);
                    fireConnectionStateChanged(ConnectionState.Connected, null);
                }
                update(locationOf(fix));
            }

            @Override
            public void onLost(String reason) {
                connected = false;
                logger.warn("AUTOCONFIG gpsd {} fix lost: {}", address, reason);
                fireConnectionStateChanged(ConnectionState.Disconnected, reason);
                if (current != null) {
                    update(staleCopyOf(current));
                }
            }
        });
        client.start();
    }

    @Override
    protected void onStop() {
        if (client != null) {
            client.stop();
            client = null;
        }
    }

    private void update(GeoPointMetaData next) {
        GeoPointMetaData previous = current;
        current = next;
        fireLocationChanged(next, previous);
    }

    private static GeoPointMetaData locationOf(Gpsd.Fix fix) {
        GeoPointMetaData location = new GeoPointMetaData(new GeoPoint(fix.latitude, fix.longitude,
                fix.altitudeHae, IGeoPoint.AltitudeReference.HAE, fix.horizontalError, fix.verticalError));
        location.setGeoPointSource(GeoPointMetaData.GPS).setAltitudeSource(GeoPointMetaData.GPS);
        location.getMetaData().setAttribute("how", "m-g");
        if (!Double.isNaN(fix.speed)) {
            location.getMetaData().setAttribute("speed", fix.speed);
        }
        if (!Double.isNaN(fix.track)) {
            location.getMetaData().setAttribute("bearing", fix.track);
        }
        return location;
    }

    /* Marked the way TAKX's own GPS provider marks a position it can no longer vouch for. */
    private static GeoPointMetaData staleCopyOf(GeoPointMetaData last) {
        GeoPointMetaData copy = new GeoPointMetaData(last);
        copy.setGeoPointSource(GeoPointMetaData.UNKNOWN).setAltitudeSource(GeoPointMetaData.UNKNOWN);
        copy.getMetaData().setAttribute("how", "m-g-l");
        return copy;
    }

    @Override
    public GeoPointMetaData getCurrentLocation() {
        return current;
    }

    @Override
    public ILocationProviderConfiguration showConfiguration(ILocationProviderConfiguration configuration) {
        return configuration;    // set by TAKX_AUTOCONFIG_GPSD, not in the GUI
    }

    @Override
    protected Configuration makeConfigurationFromRestoredState(String state) {
        return new Configuration(address.toString());
    }

    static final class Configuration implements ILocationProviderConfiguration {
        private final String address;

        Configuration(String address) {
            this.address = address;
        }

        @Override
        public boolean isEmpty() {
            return false;
        }

        @Override
        public String getRestorableState() {
            return address;
        }

        @Override
        public String getDisplayableString() {
            return address;
        }
    }
}

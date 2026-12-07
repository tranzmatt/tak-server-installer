package local.takx.autoconfig;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** The parts of the gpsd JSON protocol this plugin reads. */
final class Gpsd {
    static final int DEFAULT_PORT = 2947;
    private static final Pattern TPV = Pattern.compile("\"class\"\\s*:\\s*\"TPV\"");

    private Gpsd() {
    }

    /** A position. Values gpsd did not report are NaN. Units are degrees, metres and metres per second. */
    static final class Fix {
        final double latitude;
        final double longitude;
        final double altitudeHae;
        final double horizontalError;
        final double verticalError;
        final double speed;
        final double track;

        private Fix(String tpv) {
            latitude = number(tpv, "lat");
            longitude = number(tpv, "lon");
            altitudeHae = number(tpv, "altHAE");
            double eph = number(tpv, "eph");
            horizontalError = Double.isNaN(eph) ? Math.max(number(tpv, "epx"), number(tpv, "epy")) : eph;
            verticalError = number(tpv, "epv");
            speed = number(tpv, "speed");
            track = number(tpv, "track");
        }
    }

    /** The fix in one line from gpsd, or null if the line is not a position report with a fix. */
    static Fix parseFix(String line) {
        if (!TPV.matcher(line).find() || !(number(line, "mode") >= 2)) {
            return null;
        }
        Fix fix = new Fix(line);
        return Double.isNaN(fix.latitude) || Double.isNaN(fix.longitude) ? null : fix;
    }

    /* TPV reports are flat objects, so a field can be picked out by name without a JSON library. */
    private static double number(String json, String name) {
        Matcher m = Pattern.compile("\"" + name + "\"\\s*:\\s*(-?[0-9]+(?:\\.[0-9]+)?(?:[eE][-+]?[0-9]+)?)")
                .matcher(json);
        return m.find() ? Double.parseDouble(m.group(1)) : Double.NaN;
    }

    /** Where gpsd listens, written host or host:port. */
    static final class Address {
        final String host;
        final int port;

        private Address(String host, int port) {
            this.host = host;
            this.port = port;
        }

        static Address parse(String text) {
            String s = text.trim();
            int colon = s.lastIndexOf(':');
            String host = colon < 0 ? s : s.substring(0, colon);
            int port = colon < 0 ? DEFAULT_PORT : Integer.parseInt(s.substring(colon + 1));
            if (host.isEmpty() || port < 1 || port > 65535) {
                throw new IllegalArgumentException("not a gpsd address (host[:port]): '" + text + "'");
            }
            return new Address(host, port);
        }

        @Override
        public String toString() {
            return host + ":" + port;
        }
    }
}

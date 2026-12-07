package local.takx.autoconfig;

import org.w3c.dom.Element;
import org.w3c.dom.NodeList;
import org.xml.sax.SAXException;
import org.xml.sax.helpers.DefaultHandler;

import javax.xml.parsers.DocumentBuilder;
import javax.xml.parsers.DocumentBuilderFactory;
import javax.xml.parsers.ParserConfigurationException;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/** The first server of a TAK certificate-enrollment data package. */
final class ServerPackage {
    final String name;
    final String host;
    final int port;
    final String caFileName;
    final String caPassword;
    final byte[] caBytes;

    private ServerPackage(String name, String host, int port, String caFileName, String caPassword, byte[] caBytes) {
        this.name = name;
        this.host = host;
        this.port = port;
        this.caFileName = caFileName;
        this.caPassword = caPassword;
        this.caBytes = caBytes;
    }

    static ServerPackage read(Path zipPath) throws IOException {
        if (!Files.isRegularFile(zipPath)) {
            throw new IOException("package not found: " + zipPath);
        }
        try (ZipFile zip = new ZipFile(zipPath.toFile())) {
            Map<String, String> pref = connectionPreferences(zip);
            String[] connect = required(pref, "connectString0").split(":");
            if (connect.length != 3 || connect[0].isBlank()) {
                throw new IOException("server address is not host:port:protocol");
            }
            if (!"ssl".equals(connect[2])) {
                throw new IOException("only ssl servers are supported, not " + connect[2]);
            }
            int port = port(connect[1]);
            if (!Boolean.parseBoolean(pref.get("enrollForCertificateWithTrust0"))) {
                throw new IOException("not a certificate enrollment package");
            }
            String ca = required(pref, "caLocation0");
            String caName = ca.substring(ca.lastIndexOf('/') + 1);
            // Matched by file name: packages often say cert/ while the zip holds certs/.
            ZipEntry entry = zip.stream()
                    .filter(e -> !e.isDirectory() && e.getName().substring(e.getName().lastIndexOf('/') + 1).equals(caName))
                    .findFirst()
                    .orElseThrow(() -> new IOException("truststore " + caName + " is not in the package"));
            byte[] bytes;
            try (InputStream in = zip.getInputStream(entry)) {
                bytes = in.readAllBytes();
            }
            return new ServerPackage(pref.getOrDefault("description0", connect[0]), connect[0], port,
                    caName, required(pref, "caPassword0"), bytes);
        }
    }

    private static int port(String text) throws IOException {
        try {
            int port = Integer.parseInt(text);
            if (port > 0 && port <= 65535) {
                return port;
            }
        } catch (NumberFormatException e) {
            // reported below
        }
        throw new IOException("server address has a bad port: " + text);
    }

    private static String required(Map<String, String> pref, String key) throws IOException {
        String value = pref.get(key);
        if (value == null || value.isBlank()) {
            throw new IOException("pref file has no " + key);
        }
        return value;
    }

    /* The entries of the cot_streams section of the first .pref file that has one. */
    private static Map<String, String> connectionPreferences(ZipFile zip) throws IOException {
        for (ZipEntry entry : Collections.list(zip.entries())) {
            if (!entry.getName().endsWith(".pref")) {
                continue;
            }
            try (InputStream in = zip.getInputStream(entry)) {
                NodeList sections = parser().parse(in).getElementsByTagName("preference");
                for (int i = 0; i < sections.getLength(); i++) {
                    Element section = (Element) sections.item(i);
                    if (!"cot_streams".equals(section.getAttribute("name"))) {
                        continue;
                    }
                    Map<String, String> values = new HashMap<>();
                    NodeList entries = section.getElementsByTagName("entry");
                    for (int j = 0; j < entries.getLength(); j++) {
                        Element e = (Element) entries.item(j);
                        values.put(e.getAttribute("key"), e.getTextContent());
                    }
                    return values;
                }
            } catch (SAXException | ParserConfigurationException e) {
                // The parser's own message can quote the file, which holds a password.
                throw new IOException("cannot read the pref file " + entry.getName());
            }
        }
        throw new IOException("no pref file with server connections in the package");
    }

    private static DocumentBuilder parser() throws ParserConfigurationException {
        DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
        factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
        DocumentBuilder builder = factory.newDocumentBuilder();
        builder.setErrorHandler(new DefaultHandler());    // otherwise it prints to stderr
        return builder;
    }
}

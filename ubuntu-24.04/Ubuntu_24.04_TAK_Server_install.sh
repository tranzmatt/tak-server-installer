#!/bin/bash
##############################################################################
# TAK Server Installation Script for Ubuntu 24.04
# 
# This script will:
# - Install TAK Server (version agnostic)
# - Create Root CA and Intermediate (signing) CA
# - Enable certificate enrollment
# - Create admin and user certificates
# - Configure firewall
#
# Requirements:
# - Fresh Ubuntu 24.04 installation
# - TAK Server .deb file in same directory as this script
# - Run as root or with sudo
#
# The admin.p12 certificate will be created in /opt/tak/certs/files/
# Import this into your browser to access the WebGUI as admin
##############################################################################

echo "=========================================="
echo "TAK Server Installation for Ubuntu 24.04"
echo "=========================================="
echo ""

# Check if running as root
if [ "$EUID" -ne 0 ]; then 
    echo "ERROR: This script must be run as root"
    echo "Please run: sudo $0"
    exit 1
fi

# Platform check: this copy is written for Ubuntu 24.04 on x86_64 (amd64) and arm64 (Raspberry Pi 5, other ARM boards).
. /etc/os-release
TAK_ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
case "$TAK_ARCH" in
    amd64|arm64) ;;
    *)
        echo "ERROR: Unsupported CPU architecture: $TAK_ARCH (supported: amd64, arm64)"
        exit 1
        ;;
esac
if [ "${ID:-}" != "ubuntu" ] || [ "${VERSION_ID:-}" != "24.04" ]; then
    echo "WARNING: This script is for Ubuntu 24.04, but this system is: ${PRETTY_NAME:-unknown}"
    echo "         The matching folder in this repository is the safer choice."
    read -p "Continue anyway? (y/n): " PLATFORM_CONTINUE
    if [[ ! $PLATFORM_CONTINUE =~ ^[Yy]$ ]]; then
        echo "Cancelled"
        exit 1
    fi
fi
echo "Detected: ${PRETTY_NAME:-Ubuntu 24.04} ($TAK_ARCH)"
echo ""

# Check for unattended-upgrades running
echo "Checking for system upgrades in progress..."
if pgrep -f "/usr/bin/unattended-upgrade$" > /dev/null; then
    echo ""
    echo "************************************************************"
    echo "  YOUR OPERATING SYSTEM IS CURRENTLY DOING UPGRADES"
    echo "  We need to wait until this is done."
    echo "  The process will auto-start once updates are complete."
    echo "************************************************************"
    echo ""
    
    SECONDS=0
    while pgrep -f "/usr/bin/unattended-upgrade$" > /dev/null; do
        printf "\rWaiting... %02d:%02d elapsed" $((SECONDS/60)) $((SECONDS%60))
        sleep 2
    done
    
    echo ""
    echo ""
    echo "✓ System updates complete! Starting TAK Server installation now..."
    echo ""
    sleep 2
else
    echo "✓ No system upgrades in progress, continuing..."
    echo ""
fi

echo "=========================================="
echo "Step 1: Increasing System Limits"
echo "=========================================="

# Increase max connections for Java threads
cat <<EOF | tee --append /etc/security/limits.conf > /dev/null
* soft nofile 32768
* hard nofile 32768
EOF

echo "✓ System limits configured"

echo ""
echo "=========================================="
echo "Step 2: Installing PostgreSQL Repository"
echo "=========================================="

# Base packages. A minimal Debian or Ubuntu image can lack some of these (sudo, ufw, curl, gnupg, procps ...).
apt-get update
apt-get install -y ca-certificates curl gnupg sudo ufw procps iproute2 openssl lsb-release

# Create keyrings directory
mkdir -p /etc/apt/keyrings

# Download PostgreSQL GPG key. A dropped download used to leave an empty key file, and apt then
# failed with NO_PUBKEY 7FCC7D46ACCC4CF8 (ops #728). Retry, check what arrived, and stop if it never does.
# >>> pgdg-key
PGDG_KEY_URL="https://www.postgresql.org/media/keys/ACCC4CF8.asc"
PGDG_KEY_FILE="${PGDG_KEY_FILE:-/etc/apt/keyrings/postgresql.asc}"
download_pgdg_key() {
    local tries=5 n=1 tmp
    tmp=$(mktemp) || return 1
    while [ "$n" -le "$tries" ]; do
        # -f: an HTTP error is a failure. The file must also hold a real key, not an empty or error page.
        if curl -fsSL --connect-timeout 15 --max-time 60 -o "$tmp" "$PGDG_KEY_URL" \
            && grep -q -- "-----BEGIN PGP PUBLIC KEY BLOCK-----" "$tmp" \
            && install -m 0644 "$tmp" "$PGDG_KEY_FILE"; then
            rm -f "$tmp"
            return 0
        fi
        echo "  PostgreSQL key download failed (attempt $n of $tries)"
        [ "$n" -lt "$tries" ] && sleep $((n * 3))
        n=$((n + 1))
    done
    rm -f "$tmp"
    return 1
}
# <<< pgdg-key

if ! download_pgdg_key; then
    echo ""
    echo "ERROR: Could not download the PostgreSQL signing key from $PGDG_KEY_URL"
    echo "Check this server's internet connection (DNS, firewall, proxy), then run this script again."
    exit 1
fi

# Add PostgreSQL repository
cat <<EOF | tee /etc/apt/sources.list.d/postgresql.list > /dev/null
deb [signed-by=/etc/apt/keyrings/postgresql.asc] https://apt.postgresql.org/pub/repos/apt/ ${VERSION_CODENAME}-pgdg main
EOF

# Update package lists (no upgrade to avoid kernel prompts)
apt update

echo "✓ PostgreSQL repository added"

echo ""
echo "=========================================="
echo "Step 3: Locating TAK Server Package"
echo "=========================================="

# Get the directory where the script is located
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Look for TAK Server DEB file in script directory
# Only the full package (takserver_<ver>_all.deb) brings in PostgreSQL and the database. The split packages
# (takserver-core, takserver-database, takserver-fed-hub) also start with "takserver", so never match them here:
# takserver-core alone installs a server with no database.
DEBFILE=$(find "$SCRIPT_DIR" -maxdepth 1 \( -name "takserver_*.deb" -o -name "TAKSERVER_*.deb" \) | sort | head -n 1)

if [ -z "$DEBFILE" ]; then
    echo "ERROR: TAK Server DEB file not found!"
    echo "Looking in: $SCRIPT_DIR"
    echo "Expected filename pattern: takserver_*.deb"
    ls -la "$SCRIPT_DIR"/*.deb 2>/dev/null || echo "No .deb files found in $SCRIPT_DIR"
    echo ""
    echo "Please place the TAK Server .deb file in the same directory as this script"
    exit 1
fi

echo "Found: $(basename $DEBFILE)"

echo ""
echo "=========================================="
echo "Step 3a: Verifying Package Signature (Optional)"
echo "=========================================="

# Check if GPG key and policy files exist in script directory
if [ -f "$SCRIPT_DIR/takserver-public-gpg.key" ] && [ -f "$SCRIPT_DIR/deb_policy.pol" ]; then
    echo "GPG key and policy files found - verifying package signature..."
    
    # Install debsig-verify
    apt install -y debsig-verify
    
    # Extract policy ID from deb_policy.pol file
    POLICY_ID=$(grep 'id=' "$SCRIPT_DIR/deb_policy.pol" | head -1 | sed 's/.*id="\([^"]*\)".*/\1/')
    
    if [ -n "$POLICY_ID" ]; then
        echo "Using policy ID: $POLICY_ID"
        
        # Create directories
        mkdir -p "/usr/share/debsig/keyrings/$POLICY_ID"
        mkdir -p "/etc/debsig/policies/$POLICY_ID"
        
        # Import GPG key
        touch "/usr/share/debsig/keyrings/$POLICY_ID/debsig.gpg"
        gpg --no-default-keyring --keyring "/usr/share/debsig/keyrings/$POLICY_ID/debsig.gpg" --import "$SCRIPT_DIR/takserver-public-gpg.key"
        
        # Copy policy file
        cp "$SCRIPT_DIR/deb_policy.pol" "/etc/debsig/policies/$POLICY_ID/debsig.pol"
        
        # Verify signature
        if debsig-verify -v "$DEBFILE"; then
            echo "✓ Package signature verified successfully"
        else
            echo "⚠ WARNING: Package signature verification failed!"
            read -p "Continue anyway? (y/n): " CONTINUE
            if [[ ! $CONTINUE =~ ^[Yy]$ ]]; then
                echo "Installation cancelled"
                exit 1
            fi
        fi
    else
        echo "⚠ Could not extract policy ID from deb_policy.pol"
    fi
else
    echo "ℹ GPG verification files not found (takserver-public-gpg.key, deb_policy.pol)"
    echo "  Skipping signature verification"
    echo "  For production: download these files from https://artifacts.tak.gov"
fi

echo ""
echo "=========================================="
echo "Step 3b: Installing PostgreSQL and PostGIS"
echo "=========================================="

# >>> postgis
# TAK Server needs PostGIS from the PostgreSQL repository, and that needs a newer GDAL than Ubuntu's. Without
# Ubuntu Pro, apt upgrades GDAL by itself. With Ubuntu Pro (ESM), apt prefers ESM's gdal-data and gdal-plugins,
# so the newer ones have to be named. Every apt command is tried as a simulation first, and one that would remove
# a package is never run.

# True when "apt-get install ARGS" can be done without removing anything. The simulation is left in APT_SIM.
apt_install_removes_nothing() {
    APT_SIM="$(LC_ALL=C apt-get -s install "$@" 2>&1)" || return 1
    ! grep -q '^Remv ' <<<"$APT_SIM"
}

# The newest version from the PostgreSQL repository that both gdal-data and gdal-plugins have.
pgdg_gdal_version() {
    local plugins v
    plugins="$(apt-cache madison gdal-plugins | awk '{print $3}')"
    for v in $(apt-cache madison gdal-data | awk '$3 ~ /pgdg/ {print $3}'); do
        grep -qxF "$v" <<<"$plugins" && { echo "$v"; return 0; }
    done
    return 1
}

# Installs the PostGIS package that DEBFILE depends on.
install_postgis() {
    local pkg v why
    pkg="$(dpkg-deb -f "$1" Depends | grep -oE 'postgresql-[0-9]+-postgis-3' | head -n 1)"
    [ -n "$pkg" ] || return 0

    local args=("$pkg")
    if ! apt_install_removes_nothing "${args[@]}"; then
        why="$APT_SIM"
        if v="$(pgdg_gdal_version)"; then
            args=("gdal-data=$v" "gdal-plugins=$v" "$pkg")
            if apt_install_removes_nothing "${args[@]}"; then
                echo "apt will not pick the GDAL that $pkg needs by itself (usual with Ubuntu Pro / ESM)."
                echo "Taking gdal-data and gdal-plugins $v from the PostgreSQL repository."
            else
                why="$APT_SIM"
                args=()
            fi
        else
            args=()
        fi
        if [ "${#args[@]}" -eq 0 ]; then
            echo "ERROR: $pkg cannot be installed without breaking or removing other packages."
            if grep -q '^Remv ' <<<"$why"; then
                echo "apt would have to remove:"
                awk '/^Remv / {print "  " $2}' <<<"$why"
            else
                echo "$why" | tail -n 15
            fi
            echo "TAK Server was not installed. Fix the packages above, then run this script again."
            return 1
        fi
    fi

    if ! apt-get install -y --no-remove "${args[@]}"; then
        echo "ERROR: installing $pkg failed. TAK Server was not installed."
        return 1
    fi
    echo "✓ $pkg installed"
}
# <<< postgis

if ! install_postgis "$DEBFILE"; then
    exit 1
fi

echo ""
echo "=========================================="
echo "Step 4: Installing TAK Server"
echo "=========================================="


# TAK Server needs Java 17, but this release's default Java is 21 (and the newest java wins the "java" alternative).
# Install 17 first; it is selected after the TAK package is in (see "Selecting Java 17" below).
echo ""
echo "Installing Java 17..."
# Ubuntu 24.04 still ships OpenJDK 17: use the Ubuntu packages (full and headless JDK and JRE).
apt-get install -y openjdk-17-jdk openjdk-17-jdk-headless openjdk-17-jre openjdk-17-jre-headless \
    || echo "WARNING: could not install the OpenJDK 17 packages from the Ubuntu repositories"

# Install using dpkg
echo "Installing TAK Server package..."
dpkg -i "$DEBFILE"

# Fix any dependency issues
echo "Resolving dependencies..."
apt --fix-broken install -y --no-remove

# Selecting Java 17: installing the TAK package can pull in a newer Java as well, and the newest one wins the
# "java" alternative. Point java and keytool at 17.
echo ""
echo "Selecting Java 17..."
JAVA17_HOME=""
for d in /usr/lib/jvm/java-17-openjdk-"$(dpkg --print-architecture)" /usr/lib/jvm/zulu17-ca-"$(dpkg --print-architecture)"; do
    [ -x "$d/bin/java" ] && { JAVA17_HOME="$d"; break; }
done
if [ -n "$JAVA17_HOME" ]; then
    for tool in java keytool; do
        if [ -x "$JAVA17_HOME/bin/$tool" ]; then
            update-alternatives --install "/usr/bin/$tool" "$tool" "$JAVA17_HOME/bin/$tool" 1700 >/dev/null 2>&1 || true
            update-alternatives --set "$tool" "$JAVA17_HOME/bin/$tool" >/dev/null 2>&1 || true
        fi
    done
    echo "✓ Java 17 selected: $JAVA17_HOME"
else
    echo "WARNING: no Java 17 found under /usr/lib/jvm: TAK Server may not run on another Java version"
fi

# Verify installation
if [ "$(dpkg-query -W -f='${db:Status-Status}' takserver 2>/dev/null)" != "installed" ] || [ ! -d "/opt/tak" ]; then
    echo "ERROR: TAK Server did not install correctly!"
    echo "dpkg does not report takserver as installed, or /opt/tak does not exist"
    echo "Check the error messages above for details"
    exit 1
fi

echo "✓ TAK Server installed successfully"

# Check Java version
echo ""
echo "Checking Java version (should be 17.x)..."
if command -v java &> /dev/null; then
    java -version
else
    echo "WARNING: Java not found, it should have been installed with TAK Server"
fi

echo ""
echo "=========================================="
echo "Step 5: Starting TAK Server"
echo "=========================================="

# Reload systemd to recognize TAK services
systemctl daemon-reload

# Start TAK Server (this creates CoreConfig.xml from CoreConfig.example.xml)
echo "Starting TAK Server..."
systemctl start takserver

# Enable TAK Server to start on boot
systemctl enable takserver

echo "✓ TAK Server started"
echo "Waiting 30 seconds for TAK Server to initialize..."
sleep 30

echo ""
echo "=========================================="
echo "Step 6: Configuring Firewall"
echo "=========================================="

# Configure UFW firewall
# 22 = SSH/SFTP, 8089 = TLS client traffic, 8443 = WebTAK/HTTPS, 8446 = certificate enrollment
# Set SKIP_UFW=1 to leave the firewall alone (for hosts that manage their own firewall).
if [ "${SKIP_UFW:-0}" = "1" ]; then
    echo "SKIP_UFW=1: leaving the firewall unchanged. Make sure TCP 8089, 8443 and 8446 are reachable."
else
    echo "Configuring UFW firewall..."
    ufw allow 22/tcp
    ufw allow 8089/tcp
    ufw allow 8443/tcp
    ufw allow 8446/tcp

    # Enable UFW
    ufw --force enable

    echo "✓ Firewall configured"
fi

echo ""
echo "=========================================="
echo "Step 7: Generating Certificates"
echo "=========================================="

# Loop for certificate information entry
CERT_INFO_CONFIRMED=false
while [ "$CERT_INFO_CONFIRMED" = false ]; do
    echo ""
    echo "⚠️ Please enter ALL values in CAPITAL LETTERS with NO SPACES!"
    echo ""

    read -p 'Country (2 letters, e.g., US, CA, GB): ' CERT_COUNTRY
    read -p 'State/Province (e.g., CA, ON): ' CERT_STATE
    read -p 'City (e.g., SACRAMENTO): ' CERT_CITY
    read -p 'Organization (e.g., MYCOMPANY): ' CERT_ORG
    read -p 'Organizational Unit (e.g., IT): ' CERT_OU

    echo ""
    echo "Certificate Authority Names:"
    echo "(Use unique names with no spaces)"
    echo ""

    # Both names end up in CoreConfig.xml file paths (truststore-<ICA>.jks, <ICA>-signing.jks). A blank name
    # leaves those paths pointing at files that don't exist, and port 8443 then comes up as plain HTTP.
    ROOT_CA_NAME=""
    while [ -z "$ROOT_CA_NAME" ]; do
        read -p 'Root CA name (e.g., ROOT-CA-01): ' ROOT_CA_NAME
        [ -z "$ROOT_CA_NAME" ] && echo "  Root CA name cannot be empty."
    done
    INTERMEDIATE_CA_NAME=""
    while [ -z "$INTERMEDIATE_CA_NAME" ]; do
        read -p 'Intermediate CA name (e.g., INTERMEDIATE-CA-01): ' INTERMEDIATE_CA_NAME
        [ -z "$INTERMEDIATE_CA_NAME" ] && echo "  Intermediate CA name cannot be empty."
    done

    echo ""
    echo "Certificate Summary:"
    echo "  Country: $CERT_COUNTRY"
    echo "  State: $CERT_STATE"
    echo "  City: $CERT_CITY"
    echo "  Organization: $CERT_ORG"
    echo "  Organizational Unit: $CERT_OU"
    echo "  Root CA: $ROOT_CA_NAME"
    echo "  Intermediate CA: $INTERMEDIATE_CA_NAME"
    echo ""

    read -p "Is this correct? (y/n): " CONFIRM
    if [[ $CONFIRM =~ ^[Yy]$ ]]; then
        CERT_INFO_CONFIRMED=true
    else
        echo ""
        echo "Let's try again..."
    fi
done

# Change to certs directory
cd /opt/tak/certs/

# Delete existing certs if they exist
echo "Cleaning up any existing certificates..."
rm -rf /opt/tak/certs/files

# Backup original cert-metadata.sh if it doesn't exist yet
if [ ! -f cert-metadata.sh.original ]; then
    echo "Creating backup of original cert-metadata.sh..."
    cp cert-metadata.sh cert-metadata.sh.original
fi

# Restore cert-metadata.sh from original backup to ensure clean state
echo "Restoring cert-metadata.sh from backup..."
cp cert-metadata.sh.original cert-metadata.sh

# Update cert-metadata.sh using sed (preserves TAK's structure)
echo "Updating cert-metadata.sh with your values..."
sed -i "s/COUNTRY=US/COUNTRY=$CERT_COUNTRY/g" cert-metadata.sh
sed -i "s/STATE=\${STATE}/STATE=$CERT_STATE/g" cert-metadata.sh
sed -i "s/CITY=\${CITY}/CITY=$CERT_CITY/g" cert-metadata.sh
sed -i "s/ORGANIZATION=\${ORGANIZATION:-TAK}/ORGANIZATION=$CERT_ORG/g" cert-metadata.sh
sed -i "s/ORGANIZATIONAL_UNIT=\${ORGANIZATIONAL_UNIT}/ORGANIZATIONAL_UNIT=$CERT_OU/g" cert-metadata.sh

echo "✓ cert-metadata.sh updated"

# Set proper ownership
chown -R tak:tak /opt/tak/certs/

# Certificate file permissions (ops #832, ops #838). makeCert.sh writes every keystore (the CA signing keystores, admin.p12,
# user.p12, takserver.jks and the others) with the mode the umask gives: 664 here. Only TAK Server (user tak) needs
# them, so they and the CA private keys get owner tak and mode 600. The
# truststores hold no private key and stay readable. To copy admin.p12 off the server, use root (scp root@...) or sudo.
# Ubuntu_24.04_TAK_Server_Hardening.sh carries the same two functions, for servers installed before this
# (the CI check .github/ci/test_ca_key_modes.sh runs them and fails if the two copies differ).
# BEGIN lock_key_files
# One file: owner-only for OWNER. A missing file is fine, and a link is never followed. Arguments: FILE OWNER.
lock_key_file() {
    { [ -f "$1" ] && [ ! -L "$1" ]; } || return 0
    chown -h "$2" "$1" && chmod 600 "$1"
}

# Every file in FOLDER (default /opt/tak/certs/files) that holds a private key gets OWNER (default tak:tak) and mode 600:
# every keystore (*.jks and *.p12: the CA signing keystores, admin, user, takserver, takserver-le and any client certificate
# made with makeCert.sh) except a truststore (its name has "truststore" in it: it holds certificates only and is copied to phones),
# and the CA private keys (<CA>.key of each signing keystore, ca-do-not-share.key, root-ca-do-not-share.key).
# Safe to run again. Returns 1 if a file could not be changed.
lock_key_files() {
    local dir="${1:-/opt/tak/certs/files}" owner="${2:-tak:tak}" f rc=0
    [ -d "$dir" ] || return 0
    for f in "$dir"/*.jks "$dir"/*.p12; do
        case "${f##*/}" in *truststore*) continue ;; esac
        lock_key_file "$f" "$owner" || rc=1
        case "${f##*/}" in *-signing.*) lock_key_file "${f%-signing.*}.key" "$owner" || rc=1 ;; esac
    done
    for f in "$dir"/ca-do-not-share.key "$dir"/root-ca-do-not-share.key; do
        lock_key_file "$f" "$owner" || rc=1
    done
    return $rc
}
# END lock_key_files

echo ""
echo "Creating certificates..."
echo "This will take a few minutes..."
echo ""

# Create Root CA
echo "Creating Root CA: $ROOT_CA_NAME"
echo "$ROOT_CA_NAME" | sudo -u tak ./makeRootCa.sh

# Create Intermediate CA
echo ""
echo "Creating Intermediate CA: $INTERMEDIATE_CA_NAME"
echo -e "y\n" | sudo -u tak ./makeCert.sh ca "$INTERMEDIATE_CA_NAME"
# the CA keystores exist from here on: close the keystores made so far now, and all of them once more when every certificate is made
lock_key_files /opt/tak/certs/files tak:tak || true

# Create server certificate
echo ""
echo "Creating server certificate..."
sudo -u tak ./makeCert.sh server takserver

# Create admin certificate
echo ""
echo "Creating admin certificate..."
sudo -u tak ./makeCert.sh client admin

# Create user certificate
echo ""
echo "Creating user certificate..."
sudo -u tak ./makeCert.sh client user

echo "✓ All certificates created successfully"

if lock_key_files /opt/tak/certs/files tak:tak; then
    echo "✓ Keystores and CA keys (admin.p12, user.p12, takserver.jks, CA signing keystores): owner tak, mode 600"
else
    echo "⚠ WARNING: Could not set owner tak and mode 600 on every keystore and CA key in /opt/tak/certs/files"
    echo "  Check them: ls -l /opt/tak/certs/files/*.p12 /opt/tak/certs/files/*.jks /opt/tak/certs/files/*.key"
fi

echo ""
echo "Restarting TAK Server..."
systemctl stop takserver
sleep 10
pkill -9 -f takserver 2>/dev/null || true
sleep 5
systemctl start takserver

echo "Waiting for TAK Server to restart (90 seconds)..."
sleep 90

echo ""
echo "=========================================="
echo "Step 8: Configuring TAK Server"
echo "=========================================="

cd /opt/tak

# Configure X.509 authentication on port 8089
echo "Enabling X.509 authentication on port 8089..."
sed -i 's|<input auth="anonymous" _name="stdtcp" protocol="tcp" port="8087"/>|<input auth="x509" _name="stdssl" protocol="tls" port="8089"/>|g' CoreConfig.xml

# Configure intermediate CA as truststore
echo "Configuring intermediate CA as truststore..."
sed -i "s|truststoreFile=\"certs/files/truststore-root.jks|truststoreFile=\"certs/files/truststore-$INTERMEDIATE_CA_NAME.jks|g" CoreConfig.xml

# Enable TAK Server certificate signing (certificates valid for 3650 days / 10 years)
echo "Enabling certificate enrollment..."
sed -i 's|<vbm enabled="false"/>|<certificateSigning CA="TAKServer"><certificateConfig>\n<nameEntries>\n<nameEntry name="O" value="TAK"/>\n<nameEntry name="OU" value="TAK"/>\n</nameEntries>\n</certificateConfig>\n<TAKServerCAConfig keystore="JKS" keystoreFile="certs/files/'$INTERMEDIATE_CA_NAME'-signing.jks" keystorePass="atakatak" validityDays="3650" signatureAlg="SHA256WithRSA" />\n</certificateSigning>\n<vbm enabled="false"/>|g' CoreConfig.xml

# Enable x509 group cache
sed -i 's|<auth>|<auth x509useGroupCache="true">|g' CoreConfig.xml

echo "✓ CoreConfig.xml updated"

echo ""
echo "Restarting TAK Server with new configuration..."
systemctl stop takserver
sleep 10
pkill -9 -f takserver 2>/dev/null || true
sleep 5
systemctl start takserver

echo ""
echo "Waiting for TAK Server to fully initialize (10 minutes)..."
echo ""

# Single countdown - 600 seconds (10 minutes)
for i in {600..1}; do
    printf "\rTime remaining: %3d seconds" $i
    sleep 1
done
printf "\n"

echo ""
echo "✓ TAK Server should be fully initialized"

# Check TAK Server status
echo ""
echo "Checking TAK Server status..."
systemctl status takserver --no-pager || true

echo ""
echo "=========================================="
echo "Step 9: Promoting Admin Certificate"
echo "=========================================="

# Promote admin certificate to administrator role
echo "Promoting admin certificate to administrator..."
java -jar /opt/tak/utils/UserManager.jar certmod -A /opt/tak/certs/files/admin.pem

if [ $? -eq 0 ]; then
    echo ""
    echo "✓ Admin certificate promoted successfully"
else
    echo ""
    echo "⚠ Admin promotion failed. Ignite may not be ready yet."
    echo "  Try manually in a few minutes:"
    echo "  java -jar /opt/tak/utils/UserManager.jar certmod -A /opt/tak/certs/files/admin.pem"
    echo ""
fi

echo ""
echo "Restarting TAK Server..."
systemctl stop takserver
sleep 10
pkill -9 -f takserver 2>/dev/null || true
sleep 5
systemctl start takserver
sleep 30

echo ""
echo "=========================================="
echo "INSTALLATION COMPLETE!"
echo "=========================================="
echo ""
echo "TAK Server is now running and configured"
echo ""
echo "⚠️ IMPORTANT - Certificate Password: atakatak"
echo "   (You'll need this to import certificates into browsers/devices)"
echo ""
echo "Next Steps:"
echo "  1. Download admin certificate: /opt/tak/certs/files/admin.p12"
echo "     (only root and the tak user can read it: copy it as root, or with sudo)"
echo "  2. Import admin.p12 into your browser (password: atakatak)"
echo "  3. Access WebGUI: https://$(hostname -I | awk '{print $1}'):8443"
echo ""
echo "Certificate Files Location: /opt/tak/certs/files/"
echo "  - admin.p12 (administrator access, password: atakatak)"
echo "  - user.p12 (standard user access, password: atakatak)"
echo "  - truststore-$INTERMEDIATE_CA_NAME.p12 (CA certificate for clients)"
echo ""
echo "TAK Server Commands:"
echo "  Start:   systemctl start takserver"
echo "  Stop:    systemctl stop takserver"
echo "  Status:  systemctl status takserver"
echo "  Logs:    tail -f /opt/tak/logs/takserver-messaging.log"
echo ""
echo "=========================================="

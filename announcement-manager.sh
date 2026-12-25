#!/usr/bin/env bash
#
#
# - Fully automates Announcements Manager setup for Allmon3 and Supermon+
# - Installs required packages: sox + libsox-fmt-mp3 + git + perl + apache2 + php
# - Copies files from GitHub to /usr/local/share/announcement-manager/
# - Creates an Apache Alias so /announcement-manager/ works on both classic and ASL3 appliance systems
# - (Does not write into /usr/share/asl3-appliance/web — that directory is package-managed)
# - Installs prerequisite scripts: playaudio.sh, playglobal.sh, polite_global, polite_play & audio_convert.sh in /etc/asterisk/local/ (exact from KD5FMU repos and two custom by n5ad)
# - Creates /mp3 directory with correct permissions (2775, setgid)
# - Automatically grants access to the invoking user
# - Sets ownership & permissions on files
# - Removes old Announcement Manager installation if it exists
# - Creates hardened /etc/sudoers.d/99-supermon-announcements (freeloader-style: only exact play/convert/tts helpers, no crontab/cp/chown/chmod)
# - Cron jobs live in www-data's USER crontab (not root)
# - Uses native ASL3 asl-tts instead of a separate Piper install or wrapper script
# - Installs extra voices via asl-tts-voice into /var/lib/piper-tts
# - piper_generate.php calls asl-tts directly (no piper_prompt_tts.sh)
# - Safe & idempotent (can run multiple times)
#
# Run as root: sudo bash announcement_manager.sh
# Author: N5AD - January 2026 , July 2026 (updated for native ASL3 TTS)
# Updated October 2026: Install to /usr/local/share/announcement-manager + Apache Alias
#   (works with both classic web root and new ASL3 appliance UI per N8EI guidance)
# Updated October 2026: Added package health check and optional DAHDI removal
#   to survive broken dpkg state after kernel updates on Raspberry Pi (kernel 6.18+).
set -euo pipefail
# CONFIG
REPO_URL="https://github.com/n5ad/announcement-manager.git"
TEMP_CLONE="/tmp/announcement-manager"
TARGET_DIR="/usr/local/share/announcement-manager"
APACHE_CONF="/etc/apache2/conf-available/announcement-manager.conf"
MP3_DIR="/mp3"
LOCAL_DIR="/etc/asterisk/local"
ANNOUNCE_DIR="/usr/local/share/asterisk/sounds/announcements"
OLD_DIR="/var/www/html/supermon/custom"
#
# Helpers
#
echo_step() { echo -e "\n\033[1;34m==>\033[0m $1"; }
warn() { echo -e "\033[1;33mWARNING:\033[0m $1" >&2; }
error() { echo -e "\033[1;31mERROR:\033[0m $1" >&2; exit 1; }
check_root() { [[ $EUID -eq 0 ]] || error "Run as root (sudo)."; }
#
# STEP 1. Ensure apt is healthy, then install required packages
#
check_root
echo_step "1. Checking package system health and installing required packages"
# Fix any half-configured packages first (common after kernel updates + failed DKMS)
if ! dpkg --audit >/dev/null 2>&1 || dpkg -l 2>/dev/null | grep -qE '^..[UR]'; then
    warn "Detected broken or unconfigured packages. Attempting repair..."
    apt --fix-broken install -y || true
    dpkg --configure -a || true
fi
# Special handling for the known DAHDI/kernel 6.18+ failure on Raspberry Pi.
# Modern ASL3 (3.8.3+) no longer requires DAHDI unless you have Digium hardware.
# We only offer to remove it if it looks broken, and we always ask first.
if dpkg -l dahdi-dkms 2>/dev/null | grep -qE '^ii|^iU|^iF'; then
    DAHDI_BROKEN=false
    if ! modinfo dahdi >/dev/null 2>&1; then
        DAHDI_BROKEN=true
    fi
    # Also check for a recent failed build log
    if ls /var/lib/dkms/dahdi/*/build/make.log >/dev/null 2>&1; then
        if grep -q -E 'error:|Error|bad exit status' /var/lib/dkms/dahdi/*/build/make.log 2>/dev/null; then
            DAHDI_BROKEN=true
        fi
    fi
    if [ "$DAHDI_BROKEN" = true ]; then
        warn "DAHDI DKMS appears to have failed to build (common on recent Raspberry Pi kernels 6.18+)."
        warn "Modern ASL3 does not require DAHDI unless you have Digium telephony hardware cards."
        echo -n "Remove the broken dahdi-dkms (and related) packages so the installer can continue? (Y/n) "
        read -r remove_dahdi
        if [[ ! "$remove_dahdi" =~ ^[Nn]$ ]]; then
            echo "Removing broken DAHDI packages..."
            apt remove --purge -y dahdi-dkms dahdi-linux dahdi-source dahdi 2>/dev/null || true
            apt --fix-broken install -y || true
            dpkg --configure -a || true
            echo "DAHDI packages removed. Continuing."
        else
            warn "Leaving DAHDI in place. If apt remains broken, the installer may fail."
        fi
    fi
fi
# Now install the packages the rest of the script needs
apt update || warn "apt update failed — continuing anyway"
apt install -y git || error "Failed to install git. Check internet/apt sources or run: sudo apt --fix-broken install"
apt install -y sox libsox-fmt-mp3 perl || error "Failed to install sox/perl."
apt install -y php-curl || error "Failed to install php-curl."
# Apache + PHP needed for the web UI when Supermon is not already providing them
apt install -y apache2 libapache2-mod-php php php-common || error "Failed to install apache2/php."
systemctl enable --now apache2 2>/dev/null || true
if ! command -v git >/dev/null 2>&1; then
    error "git is still not installed after apt. Check your internet or apt sources."
fi
echo "All required packages (sox, libsox-fmt-mp3, git, perl, php-curl, apache2, php) installed or already present."
echo ""
echo " Announcements Manager - Full Setup"
echo "GitHub Repo: $REPO_URL"
echo "Target dir: $TARGET_DIR"
echo "MP3 dir: $MP3_DIR"
echo "Local scripts dir: $LOCAL_DIR"
echo ""
echo -n "Continue setup? (y/N) "
read -r answer
[[ "$answer" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
# STEP 2. Prompt for AllStar node numbers on this server
echo ""
echo_step "2. Enter every AllStar node number on this server"
echo "One node, or several separated by spaces or commas."
echo -n "Node numbers (e.g., 654580 654581): "
read -r NODE_INPUT
NODE_INPUT="${NODE_INPUT//,/ }"
NODE_LIST=()
for n in $NODE_INPUT; do
    if [[ ! "$n" =~ ^[0-9]+$ ]]; then
        error "Invalid node number: $n (digits only)."
    fi
    NODE_LIST+=("$n")
done
if [[ ${#NODE_LIST[@]} -eq 0 ]]; then
    error "At least one node number is required."
fi
NODE_NUMBER="${NODE_LIST[0]}"
echo "Using node numbers: ${NODE_LIST[*]}"
echo "Default node: $NODE_NUMBER"
mkdir -p "$LOCAL_DIR"
NODES_FILE="$LOCAL_DIR/announcement-nodes.conf"
printf '%s\n' "${NODE_LIST[@]}" > "$NODES_FILE"
chmod 644 "$NODES_FILE"
echo "Wrote allowed nodes to $NODES_FILE"
# update allmon3.ini: append the iframe as the last line (no node section lookup)
INI_FILE="/etc/allmon3/allmon3.ini"
IFRAME_LINE="iframepost=/announcement-manager/allmon-announcement-frame.php"
if [[ -f "$INI_FILE" ]]; then
    BACKUP_FILE="${INI_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
    cp -v "$INI_FILE" "$BACKUP_FILE"
    echo "Backup created: $BACKUP_FILE"
    echo "(Restore anytime with: cp \"$BACKUP_FILE\" \"$INI_FILE\")"
    echo ""
    if grep -qxF "$IFRAME_LINE" "$INI_FILE"; then
        echo "iframepost line already present in $INI_FILE → skipping"
    else
        # Ensure the file ends with a newline before appending
        if [[ -s "$INI_FILE" ]] && [[ -n "$(tail -c1 "$INI_FILE")" ]]; then
            echo "" >> "$INI_FILE"
        fi
        echo "$IFRAME_LINE" >> "$INI_FILE"
        echo "Appended iframe as the last line of $INI_FILE"
    fi
    echo ""
    echo "=== Resulting $INI_FILE ==="
    cat "$INI_FILE"
    echo ""
    echo "=== Diff vs backup ==="
    diff -u "$BACKUP_FILE" "$INI_FILE" || true
else
    warn "Allmon3 ini not found at $INI_FILE — skipped iframe insert. Supermon-only installs can ignore this."
fi
# STEP 3. Clone repo
echo_step "3. Cloning GitHub repo"
rm -rf "$TEMP_CLONE"
git clone --depth 1 "$REPO_URL" "$TEMP_CLONE" || error "Git clone failed"
# STEP 4. Copy PHP & inc files
echo_step "4. Copying files to $TARGET_DIR"
mkdir -p "$TARGET_DIR"
cp -v "$TEMP_CLONE"/*.{php,inc} "$TARGET_DIR"/ 2>/dev/null || warn "No .php/.inc files found"

# STEP 4b. Create Apache Alias so /announcement-manager/ works everywhere
echo_step "4b. Configuring Apache Alias for /announcement-manager/"
cat > "$APACHE_CONF" << EOF
##
## Configuration for the Announcement Manager application
##
Alias /announcement-manager $TARGET_DIR

<Directory $TARGET_DIR>
    Options -Indexes +FollowSymLinks
    AllowOverride None
    Require all granted
</Directory>
EOF
chmod 644 "$APACHE_CONF"
chown root:root "$APACHE_CONF"

# Enable the conf and reload Apache
if command -v a2enconf >/dev/null 2>&1; then
    a2enconf announcement-manager >/dev/null 2>&1 || true
    systemctl reload apache2 2>/dev/null || systemctl reload apache2.service 2>/dev/null || true
    echo "Apache Alias enabled: /announcement-manager → $TARGET_DIR"
else
    warn "a2enconf not found — you may need to enable the conf manually"
fi
# Keep TEMP_CLONE until after helper scripts are installed (step 8)
# STEP 5. Create /mp3 dir + permissions
echo_step "5. Creating /mp3 directory"
mkdir -p "$MP3_DIR"
MP3_USER="${SUDO_USER:-$(whoami)}"
echo "Granting /mp3 access to user: $MP3_USER"
if id -nG "$MP3_USER" | grep -qw "www-data"; then
    echo "$MP3_USER is already in www-data group"
else
    echo "Adding $MP3_USER to www-data group"
    usermod -aG www-data "$MP3_USER"
fi
chown -R www-data:www-data "$MP3_DIR"
chmod -R 2775 "$MP3_DIR"
echo "MP3 directory permissions set with setgid. $MP3_USER can now access /mp3."

# Ensure asterisk can write WAV files generated by asl-tts into /mp3
if id -nG asterisk | grep -qw "www-data"; then
    echo "asterisk is already in www-data group"
else
    echo "Adding asterisk user to www-data group (required for asl-tts to write to /mp3)"
    usermod -aG www-data asterisk
fi
# STEP 6. Set ownership & permissions on custom files
echo_step "6. Setting ownership & permissions"
chown -R www-data:www-data "$TARGET_DIR"
find "$TARGET_DIR" -type f -name "*.php" -exec chmod 644 {} \;
find "$TARGET_DIR" -type f -name "*.inc" -exec chmod 644 {} \;
# STEP 7. Create Announcements dir + permissions
echo_step "7. Creating Announcements dir + permissions"
mkdir -p "$ANNOUNCE_DIR"
chown -R www-data:www-data "$ANNOUNCE_DIR"
chmod -R 2775 "$ANNOUNCE_DIR"
sudo rm -rf "$OLD_DIR"
# STEP 8. Install prerequisite scripts in /etc/asterisk/local/ (if missing)
echo_step "8. Installing prerequisite scripts in $LOCAL_DIR"
mkdir -p "$LOCAL_DIR"
chown asterisk:asterisk "$LOCAL_DIR" 2>/dev/null || chown root:root "$LOCAL_DIR"
chmod 755 "$LOCAL_DIR"
# ----- playback scripts (always refreshed; node is an argument) -----
write_play_script() {
    local dest="$1"
    local cmd="$2"
    if [[ -f "$dest" ]]; then
        cp -a "$dest" "${dest}.bak.$(date +%Y%m%d-%H%M%S)"
        echo "Backed up existing $dest"
    fi
    cat > "$dest" << EOF
#!/bin/bash
# Usage: \$(basename "\$0") <node> <audio_file_without_extension>
NODES_FILE="/etc/asterisk/local/announcement-nodes.conf"
if [ "\$(id -u)" -ne 0 ]; then
    echo "This script must be run with sudo or as root."
    exit 1
fi
if [ -z "\$1" ] || [ -z "\$2" ]; then
    echo "Usage: \$0 <node> <audio_file_without_extension>"
    exit 1
fi
NODE="\$1"
FILE="\$2"
case "\$NODE" in
    ''|*[!0-9]*) echo "Invalid node number: \$NODE"; exit 1 ;;
esac
if [ -f "\$NODES_FILE" ] && ! grep -qx "\$NODE" "\$NODES_FILE"; then
    echo "Node \$NODE is not listed in \$NODES_FILE"
    exit 1
fi
${cmd}
EOF
    chmod 755 "$dest"
    chown asterisk:asterisk "$dest" 2>/dev/null || chown root:root "$dest"
    echo "Installed $dest"
}

write_polite_script() {
    local dest="$1"
    local cmd="$2"
    if [[ -f "$dest" ]]; then
        cp -a "$dest" "${dest}.bak.$(date +%Y%m%d-%H%M%S)"
        echo "Backed up existing $dest"
    fi
    cat > "$dest" << EOF
#!/bin/bash
# Usage: \$(basename "\$0") <node> <audio_file_without_extension>
NODES_FILE="/etc/asterisk/local/announcement-nodes.conf"
NODE="\$1"
FILE="\$2"
MAX_WAIT=300
CHECK_INTERVAL=1
TAIL_DELAY=2
if [ "\$(id -u)" -ne 0 ]; then
    echo "This script must be run with sudo or as root."
    exit 1
fi
if [ -z "\$NODE" ] || [ -z "\$FILE" ]; then
    echo "Usage: \$0 <node> <audio_file_without_extension>"
    exit 1
fi
case "\$NODE" in
    ''|*[!0-9]*) echo "Invalid node number: \$NODE"; exit 1 ;;
esac
if [ -f "\$NODES_FILE" ] && ! grep -qx "\$NODE" "\$NODES_FILE"; then
    echo "Node \$NODE is not listed in \$NODES_FILE"
    exit 1
fi
is_busy() {
    RESULT=\$(asterisk -rx "rpt show variables \$NODE" 2>/dev/null | grep "RPT_RXKEYED" | awk -F= '{print \$2}' | tr -d ' ')
    [ "\$RESULT" = "1" ]
}
WAITED=0
while true; do
    if is_busy; then
        sleep \$CHECK_INTERVAL
        WAITED=\$((WAITED + CHECK_INTERVAL))
        if [ "\$WAITED" -ge "\$MAX_WAIT" ]; then
            break
        fi
    else
        sleep \$TAIL_DELAY
        if is_busy; then
            continue
        fi
        break
    fi
done
${cmd}
EOF
    chmod 755 "$dest"
    chown asterisk:asterisk "$dest" 2>/dev/null || chown root:root "$dest"
    echo "Installed $dest"
}

write_play_script "$LOCAL_DIR/playaudio.sh" '/usr/sbin/asterisk -rx "rpt localplay ${NODE} ${FILE}"'
write_play_script "$LOCAL_DIR/playglobal.sh" '/usr/sbin/asterisk -rx "rpt playback ${NODE} ${FILE}"'
write_polite_script "$LOCAL_DIR/polite_play.sh" '/usr/sbin/asterisk -rx "rpt localplay ${NODE} ${FILE}"'
write_polite_script "$LOCAL_DIR/polite_global.sh" '/usr/sbin/asterisk -rx "rpt playback ${NODE} ${FILE}"'
# ----- audio_convert.sh -----
# Single source of truth: copy from the cloned repo (not an embedded copy)
CONVERT_SCRIPT="$LOCAL_DIR/audio_convert.sh"
if [[ -f "$TEMP_CLONE/audio_convert.sh" ]]; then
    echo "Installing/updating $CONVERT_SCRIPT from repository"
    cp -v "$TEMP_CLONE/audio_convert.sh" "$CONVERT_SCRIPT"
    chmod +x "$CONVERT_SCRIPT"
    chown asterisk:asterisk "$CONVERT_SCRIPT" 2>/dev/null || chown root:root "$CONVERT_SCRIPT"
    chmod 755 "$CONVERT_SCRIPT"
    echo "audio_convert.sh installed/updated successfully."
else
    warn "audio_convert.sh not found in repo clone — leaving existing $CONVERT_SCRIPT (if any)"
fi
# Temp clone no longer needed
rm -rf "$TEMP_CLONE"
# STEP 9. Safely patch link.php to include announcement manager (instead of full overwrite)
echo_step "9. Updating footer.inc and restoring link.php (Announcement Manager integration)"
# Define paths
LINK_PHP="/var/www/html/supermon/link.php"
FOOTER_INC="/var/www/html/supermon/footer.inc"
CSS_FILE="/var/www/html/supermon/supermon.css"
BACKUP_SUFFIX=".bak.$(date +%Y%m%d-%H%M%S)"
# === 1. Restore / Fix link.php to desired ending ===
echo_step "10a. Restoring link.php - removing announcement if previously installed"
if [ -f "$LINK_PHP" ]; then
    BACKUP_LINK="${LINK_PHP}${BACKUP_SUFFIX}"
    cp -v "$LINK_PHP" "$BACKUP_LINK"
    echo "Backup of link.php created: $BACKUP_LINK"
    # ONLY remove the announcement include line - nothing else
    if grep -q 'include_once.*custom/announcement\.inc' "$LINK_PHP"; then
        sed -i '/include_once.*custom\/announcement\.inc/d' "$LINK_PHP"
        echo "Removed include_once \"custom/announcement.inc\"; from link.php"
    else
        echo "Announcement include not found in link.php - no change needed"
    fi
    # Fix permissions
    chown www-data:www-data "$LINK_PHP" 2>/dev/null || true
    chmod 644 "$LINK_PHP" 2>/dev/null || true
else
    echo " → link.php not found →skipping"
fi
echo_step "10b. Adding announcement to footer.inc"
FOOTER_INC="/var/www/html/supermon/footer.inc"
BACKUP_SUFFIX=".bak.$(date +%Y%m%d-%H%M%S)"
if [ ! -f "$FOOTER_INC" ]; then
    echo " → footer.inc not found →skipping"
else
    BACKUP_FOOTER="${FOOTER_INC}${BACKUP_SUFFIX}"
    cp -v "$FOOTER_INC" "$BACKUP_FOOTER"
    echo "Backup of footer.inc created: $BACKUP_FOOTER"
    if grep -q 'include_once.*announcement-manager/announcement\.inc' "$FOOTER_INC"; then
        echo "Announcement include already present — →skipping"
    else
        echo "Patching footer.inc..."
        awk -v target="$TARGET_DIR" '
        # Look for the start of the if block
        /if \(\$_SESSION\['"'"'sm61loggedin'"'"'\] === true\) \{/ {
            print
            inblock = 1
            next
        }
        # When we find the closing ?> while inside the block, insert after it
        inblock && /^\s*\?>\s*$/ {
            print
            print "<?php include_once \"" target "/announcement.inc\"; ?> <br><br>"
            inblock = 0
            next
        }
        { print }
        ' "$FOOTER_INC" > "$FOOTER_INC.tmp" && mv "$FOOTER_INC.tmp" "$FOOTER_INC"
        echo "footer.inc patched correctly (include added after ?>)."
    fi
    chown www-data:www-data "$FOOTER_INC" 2>/dev/null || true
    chmod 644 "$FOOTER_INC" 2>/dev/null || true
fi
echo_step "10c. Appending footer CSS to supermon.css"
CSS_FILE="/var/www/html/supermon/supermon.css"
BACKUP_SUFFIX=".bak.$(date +%Y%m%d-%H%M%S)"
if [ -f "$CSS_FILE" ]; then
    BACKUP_CSS="${CSS_FILE}${BACKUP_SUFFIX}"
    cp -v "$CSS_FILE" "$BACKUP_CSS"
    echo "Backup of supermon.css created: $BACKUP_CSS"
    # Check to see if previously updated
    if grep -q "ANNOUNCEMENT_MANAGER" "$CSS_FILE"; then
        echo "CSS already contains Announcement Manager footer styles — →skipping"
    else
        echo "Appending Announcement Manager footer styles..."
        cat << 'EOF' >> "$CSS_FILE"
#footer {
    /* ANNOUNCEMENT_MANAGER */
    max-width: 75%;
    margin: 0 auto;
    padding: 0 15px;
}
EOF
        echo "supermon.css updated with footer styles."
    fi
    chown www-data:www-data "$CSS_FILE" 2>/dev/null || true
    chmod 644 "$CSS_FILE" 2>/dev/null || true
else
    echo " → $CSS_FILE not found →skipping CSS update"
fi
echo "Section 10 completed successfully."
echo_step "10.1. Applying your preferred IPv4 LAN detection"
if [ ! -f "$LINK_PHP" ]; then
    echo " â†’ link.php missing â†’ →skipping 10.1"
else
  
    sed -i '/if (empty(\$WANONLY)) {/,/}/d' "$LINK_PHP"
   
   
    cat > /tmp/ip-block.txt << 'EOF'
if (empty($WANONLY)) {
   $myip = exec("$WGET -t 1 -T 3 -q -O- http://checkip.dyndns.org:8245 |$CUT -d':' -f2 |$CUT -d' ' -f2 |$CUT -d'<' -f1");
   $WL=""; $mylanip = exec("ip -4 addr show scope global | awk '/inet/ {print $2}' | cut -d/ -f1 | head -1");
EOF
   
    # Append it right after the $mgrport line (anchor point)
    sed -i "/\$mgrport = exec.*port = /r /tmp/ip-block.txt" "$LINK_PHP"
   
    # Clean up temp file
    rm -f /tmp/ip-block.txt
   
    # Optional: nicer label in printed line
    sed -i 's|\[ \$hostname \] \[ WAN:.*\] \[ .*LAN: \${mylanip} \]|[ $hostname ] [ WAN: ${myip} ] [ LAN: ${mylanip} ]|g' "$LINK_PHP"
   
    chown www-data:www-data "$LINK_PHP" 2>/dev/null || true
    chmod 644 "$LINK_PHP" 2>/dev/null || true
   
    echo "Preferred IPv4 LAN block inserted successfully."
fi
# STEP 12. Create hardened sudoers rule for www-data (freeloader-style)
echo_step "12. Creating hardened sudoers rule for www-data (/etc/sudoers.d/99-supermon-announcements)"
SUDOERS_FILE="/etc/sudoers.d/99-supermon-announcements"
    cat > "$SUDOERS_FILE" << 'EOF'
# /etc/sudoers.d/99-supermon-announcements
# Hardened Announcement Manager - N5AD
# Managed by announcement_manager.sh — do not edit manually
# Principle: www-data may only run the exact helper scripts below (freeloader-style)
# Cron jobs now live in www-data's own user crontab (no root crontab access)

# Playback (local + global + polite variants)
www-data ALL=(root) NOPASSWD: /etc/asterisk/local/playaudio.sh
www-data ALL=(root) NOPASSWD: /etc/asterisk/local/playglobal.sh
www-data ALL=(root) NOPASSWD: /etc/asterisk/local/polite_play.sh
www-data ALL=(root) NOPASSWD: /etc/asterisk/local/polite_global.sh

# Audio conversion (MP3/WAV → .ul)
www-data ALL=(root) NOPASSWD: /etc/asterisk/local/audio_convert.sh

# ASL-TTS generation (runs as the asterisk user)
www-data ALL=(asterisk) NOPASSWD: /usr/bin/asl-tts

# NO crontab, cp, chown, chmod, or rm privileges
EOF
    chmod 0440 "$SUDOERS_FILE"
    chown root:root "$SUDOERS_FILE"
    echo "Hardened sudoers file created successfully (no crontab / cp / chown / chmod)."
# STEP 13. Force upgrade to asl3-tts 3.0 from the normal AllStarLink repo
echo_step "13. Forcing asl3-tts 3.0 (normal repo) and installing voices"

# Make sure we are on the normal/main AllStarLink repo
if command -v asl-repo-switch >/dev/null 2>&1; then
    echo "Ensuring AllStarLink repository is on main..."
    asl-repo-switch -l main || warn "asl-repo-switch failed — continuing"
else
    warn "asl-repo-switch not found. Make sure the normal AllStarLink repo is enabled."
fi

apt update || warn "apt update failed — continuing anyway"

# Remove any existing asl3-tts (old 2.x or otherwise)
if dpkg -l asl3-tts 2>/dev/null | grep -q '^ii'; then
    echo "Removing existing asl3-tts package..."
    apt remove -y asl3-tts || warn "apt remove asl3-tts failed"
    apt autoremove -y || true
fi

# Force install of the current package from the normal repo
echo "Installing asl3-tts (expecting 3.x)..."
apt install -y asl3-tts || error "Failed to install asl3-tts. Check that the AllStarLink repo is enabled."

# Show what we actually got
dpkg -l asl3-tts || true
echo "Installed version:"
dpkg -s asl3-tts 2>/dev/null | grep -E '^(Version|Package):' || true

# Install recommended voices using the official asl-tts-voice tool
# (amy-low is no longer the package default; we still want it plus Norman and the others)
echo "Installing recommended voices via asl-tts-voice..."
for voice in en_US-amy-low en_US-lessac-low en_US-joe-medium en_US-kristin-medium en_US-ryan-low en_US-norman-medium; do
    echo "Installing voice: $voice"
    asl-tts-voice install "$voice" || warn "Failed to install $voice (it may not exist yet or the tool is unavailable)"
done

echo "ASL3 TTS voices ready in /var/lib/piper-tts"

# Optional: keep the lessac length_scale tweak if the file exists after install
if [[ -f "/var/lib/piper-tts/en_US-lessac-low.onnx.json" ]]; then
    echo "Setting Piper voice speed (length_scale = 1.2) for lessac-low"
    JSON_FILE="/var/lib/piper-tts/en_US-lessac-low.onnx.json"
    cp -f "$JSON_FILE" "${JSON_FILE}.orig" 2>/dev/null || true
    sed -i 's/"length_scale"[[:space:]]*:[[:space:]]*[0-9.]\+/"length_scale": 1.2/' "$JSON_FILE" || true
    if grep -q '"length_scale": 1.2' "$JSON_FILE"; then
        echo "Successfully set length_scale to 1.2 for lessac-low"
    else
        echo "Warning: length_scale was not changed for lessac-low"
    fi
fi

# Optional cleanup of old custom Piper install
if [[ -d /opt/piper ]]; then
    echo "Old /opt/piper installation detected."
    echo -n "Remove the old custom Piper install at /opt/piper? (y/N) "
    read -r remove_old
    if [[ "$remove_old" =~ ^[Yy]$ ]]; then
        rm -rf /opt/piper
        echo "Removed /opt/piper"
    else
        echo "Leaving /opt/piper in place"
    fi
fi

# STEP 14 removed — piper_prompt_tts.sh is no longer used.
# piper_generate.php now calls asl-tts directly.

# STEP 15. Test asl-tts installation
echo_step "15. Testing asl-tts installation"
if command -v asl-tts >/dev/null 2>&1; then
    echo "Running a short asl-tts test (writes to /mp3/asl-tts-test.wav)..."
    sudo -u asterisk asl-tts -n "$NODE_NUMBER" -t "This is a test of asl-tts from the Announcement Manager installer" \
        -F wav -f /mp3/asl-tts-test || warn "asl-tts test command failed"
    ls -l /mp3/asl-tts-test.wav 2>/dev/null || warn "Test WAV was not created (check permissions or asl-tts output)"
else
    warn "asl-tts command not found — test skipped"
fi

# FINAL STEP: Restart services
echo_step "16. Restarting services (Allmon3 + Apache2)"
sudo systemctl restart allmon3 2>/dev/null || warn "Could not restart allmon3 (may not be installed)"
sudo systemctl restart apache2
echo "I hope you get a lot of use from this"
echo "Log into Supermon or Allmon3 and Announcements Manager should now appear at the bottom."
echo "73 N5AD"

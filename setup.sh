#!/bin/bash

# Exit immediately if a command exits with a non-zero status
set -e

# Positional arguments
REMOTE_IP=$1
REMOTE_USER=$2
REMOTE_PASS=$3
NEW_USER="thinclient"

# 1. Validation
if [ -z "$REMOTE_IP" ] || [ -z "$REMOTE_USER" ] || [ -z "$REMOTE_PASS" ]; then
    echo "❌ Error: Missing arguments."
    echo "Usage: setup.sh <IP> <USER> <PASS>"
    exit 1
fi
. /etc/os-release

if [ "${ID:-}" != "raspbian" ]; then
    echo "❌ Error: Unsupported OS detected (${ID:-unknown}). This setup script requires Raspberry Pi OS (raspbian)."
    exit 1
fi
if [ -z "$VERSION_ID" ]; then
    echo "❌ Error: Could not determine OS version from /etc/os-release."
    exit 1
fi
if [ "$VERSION_ID" -lt 8 ]; then
    echo "❌ Error: Debian $VERSION_ID (${VERSION_CODENAME:-unknown}) predates systemd — not supported."
    exit 1
fi

echo "🚀 Installing Thin Client (OS detected: ${VERSION_CODENAME:-unknown} / Debian $VERSION_ID)..."

# 2. Check for Conflicting Display Manager
if systemctl is-enabled display-manager.service &>/dev/null; then
    FOUND_DM=""
    for dm in lightdm gdm gdm3 sddm xdm lxdm slim; do
        if systemctl is-enabled "$dm" &>/dev/null; then
            FOUND_DM="$dm"
            break
        fi
    done
    DM_LABEL="${FOUND_DM:-display-manager}"
    echo "❌ Error: A display manager is already configured on this system (${DM_LABEL})."
    echo "   This script will not install over an existing graphical session manager."
    echo ""
    echo "   To proceed, disable it first:"
    echo "     sudo systemctl disable ${DM_LABEL}"
    echo "     sudo reboot"
    echo ""
    echo "   Then re-run this script on the headless system."
    exit 1
fi

# 3. Install Dependencies
apt-get update
apt-get install freerdp3-sdl

# 4. Create Dedicated User
if ! id "$NEW_USER" &>/dev/null; then
    useradd -m -s /bin/bash "$NEW_USER"
fi

# 5. Group Assignment (Hardware Acceleration)
for grp in video input render dialout; do
    if getent group "$grp" >/dev/null; then
        usermod -aG "$grp" "$NEW_USER"
    fi
done

# 6. Create RDP Loop Script
RDP_SCRIPT="/home/$NEW_USER/start-rdp.sh"
cat <<EOF > "$RDP_SCRIPT"
#!/bin/bash
LOG=/home/$NEW_USER/rdp.log
rm -f "\$LOG"
while true; do
    echo "[\$(date)] Starting wlfreerdp..." >> "\$LOG"
    sdl-freerdp3 /v:$REMOTE_IP /u:$REMOTE_USER /p:$REMOTE_PASS /f /cert:ignore /network:auto >> "\$LOG" 2>&1
    echo "[\$(date)] wlfreerdp exited with code \$?" >> "\$LOG"
    sleep 2
done
EOF
chmod +x "$RDP_SCRIPT"

# 7. Create Borderless Sway Config
CONFIG_DIR="/home/$NEW_USER/.config/sway"
mkdir -p "$CONFIG_DIR"

cat <<EOF > "$CONFIG_DIR/config"
set \$mod Mod4

# --- BORDERLESS MANAGEMENT ---
default_border none
default_floating_border none
font pango:monospace 0
titlebar_border_thickness 0
for_window [app_id=".*"] border pixel 0

# UI Lockdown
bar mode hide

# DEBUG: launch a terminal instead of RDP
exec /home/$NEW_USER/start-rdp.sh
EOF

# 8. Configure .bash_profile for Session Lockdown
cat <<EOF > /home/$NEW_USER/.bash_profile
# Replace shell with Sway (no shell to fall back to)
if [[ -z "\$DISPLAY" && "\$(tty)" == /dev/tty1 ]]; then
  rm -f /home/thinclient/sway.log
  exec sway > /home/thinclient/sway.log 2>&1
fi
EOF

# 9. Configure Systemd for Console Auto-Login
GETTY_CONF="/etc/systemd/system/getty@tty1.service.d"
mkdir -p "$GETTY_CONF"
cat <<EOF > "$GETTY_CONF/override.conf"
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin $NEW_USER --noclear %I \$TERM
EOF

# 10. Set Permissions
chown -R "$NEW_USER:$NEW_USER" "/home/$NEW_USER/"
chmod +x "/home/$NEW_USER/.bash_profile"

# 11. Generate Uninstall Script
UNINSTALL_SCRIPT="/usr/local/sbin/thinclient-uninstall.sh"
cat <<'UNINSTALL' > "$UNINSTALL_SCRIPT"
#!/bin/bash
set -e

echo "🧹 Uninstalling Raspberry Pi Thin Client..."

# Remove getty autologin override
if [ -d /etc/systemd/system/getty@tty1.service.d ]; then
    rm -rf /etc/systemd/system/getty@tty1.service.d
    echo "  ✔ Removed getty autologin override"
fi

# Remove thinclient user and home directory (includes start-rdp.sh and logs)
if id thinclient &>/dev/null; then
    userdel -r thinclient 2>/dev/null || true
    echo "  ✔ Removed thinclient user"
fi

# Reload systemd
systemctl daemon-reload
systemctl reset-failed

echo ""
echo "📦 Note: The following packages were installed and have NOT been removed:"
echo "     sway, freerdp2-wayland"
echo "   Remove them manually if no longer needed:"
echo "     sudo apt-get remove sway freerdp2-wayland"
echo ""
echo "✅ Thin client removed. Rebooting in 3 seconds..."
rm -f "$0"
sleep 3
reboot
UNINSTALL

chmod +x "$UNINSTALL_SCRIPT"
echo "  ✔ Uninstall script written to $UNINSTALL_SCRIPT"

echo "✨ Setup complete. Rebooting in 3 seconds..."
sleep 3
reboot

#!/bin/bash
# ============================================================
#  Installer: BT DPI-Touchscreen am Raspberry Pi (GPIO)
#  Aufruf:
#  curl -sSL https://raw.githubusercontent.com/DEIN-GITHUB-NAME/pi-touchscreen/main/install.sh | sudo bash
# ============================================================
set -e

# >>> HIER DEINEN GITHUB-NAMEN EINTRAGEN <<<
GITHUB_USER="DEIN-GITHUB-NAME"
REPO="pi-touchscreen"
BRANCH="main"
RAW="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO}/${BRANCH}"

INSTALL_DIR="/opt/touch-driver"
TMP_DIR="$(mktemp -d)"

echo "=== Touchscreen-Installer ==="

# --- Root-Check ---
if [ "$EUID" -ne 0 ]; then
    echo "FEHLER: Bitte mit sudo ausführen."
    exit 1
fi

# --- System erkennen (Buster: /boot, Bookworm+: /boot/firmware) ---
if [ -f /boot/firmware/config.txt ]; then
    CONFIG="/boot/firmware/config.txt"
    NEW_OS=1
else
    CONFIG="/boot/config.txt"
    NEW_OS=0
fi
. /etc/os-release
echo "System: ${PRETTY_NAME}"
echo "Config: ${CONFIG}"

# --- 1. Pakete installieren ---
echo ">>> [1/5] Installiere Pakete..."
apt-get update
apt-get install -y python3-pip python3-evdev python3-rpi.gpio i2c-tools curl

# pip-Flag nur verwenden, wenn die pip-Version es kennt (Bookworm ja, Buster nein)
PIP_FLAG=""
if pip3 install --help 2>/dev/null | grep -q "break-system-packages"; then
    PIP_FLAG="--break-system-packages"
fi

apt-get install -y python3-smbus2 || pip3 install smbus2 $PIP_FLAG
pip3 install rpi-hardware-pwm $PIP_FLAG

# --- 2. Dateien von GitHub holen ---
echo ">>> [2/5] Lade Dateien von GitHub..."
for f in config.txt touch_driver.py touch.service; do
    curl -fsSL "${RAW}/${f}" -o "${TMP_DIR}/${f}"
done

# --- 3. config.txt ersetzen (mit Backup) ---
echo ">>> [3/5] Schreibe ${CONFIG} ..."
BACKUP="${CONFIG}.backup-$(date +%Y%m%d-%H%M%S)"
cp "$CONFIG" "$BACKUP"
echo "    Backup der alten Config: ${BACKUP}"
cp "${TMP_DIR}/config.txt" "$CONFIG"

if [ "$NEW_OS" -eq 1 ]; then
    # Bei Bookworm fkms aktivieren, sonst Blackscreen beim Booten
    sed -i 's/^#dtoverlay=vc4-fkms-v3d/dtoverlay=vc4-fkms-v3d/' "$CONFIG"
    echo "    Bookworm erkannt: dtoverlay=vc4-fkms-v3d aktiviert."
fi

# --- 4. Treiber installieren ---
echo ">>> [4/5] Installiere Touch-Treiber nach ${INSTALL_DIR} ..."
mkdir -p "$INSTALL_DIR"
cp "${TMP_DIR}/touch_driver.py" "${INSTALL_DIR}/touch_driver.py"
chmod 755 "${INSTALL_DIR}/touch_driver.py"

# --- 5. Autostart-Service einrichten ---
echo ">>> [5/5] Richte Autostart-Service ein..."
systemctl stop touch.service 2>/dev/null || true
cp "${TMP_DIR}/touch.service" /etc/systemd/system/touch.service
systemctl daemon-reload
systemctl enable touch.service

rm -rf "$TMP_DIR"

echo ""
echo "=== Installation abgeschlossen! ==="
echo "Hinweis Bookworm: Für schönere Schrift im Terminal 'lxappearance' starten"
echo "und unter Schrift die Kantenglättung deaktivieren."
echo ""

# Rückfrage über /dev/tty, weil stdin beim 'curl | bash' belegt ist
ANSWER="j"
if [ -e /dev/tty ]; then
    read -r -p "Jetzt neu starten? [J/n] " ANSWER < /dev/tty || ANSWER="j"
fi
case "$ANSWER" in
    n|N) echo "Bitte später manuell neu starten: sudo reboot" ;;
    *)   echo "Starte neu..."; reboot ;;
esac

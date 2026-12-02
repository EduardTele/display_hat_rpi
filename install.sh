#!/bin/bash
# ============================================================
#  Installer: BT DPI-Touchscreen am Raspberry Pi (GPIO)
#  Aufruf:
#  curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | sudo bash
#
#  Unterstützt: Buster, Bullseye, Bookworm, Trixie (32 und 64 Bit)
# ============================================================
set -e

GITHUB_USER="EduardTele"
REPO="display_hat_rpi"
BRANCH="main"
RAW="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO}/${BRANCH}"

INSTALL_DIR="/opt/touch-driver"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

info() { echo ">>> $*"; }
warn() { echo "    WARNUNG: $*"; }

echo "=== Touchscreen-Installer ==="

# --- Root-Check ---
if [ "$EUID" -ne 0 ]; then
    echo "FEHLER: Bitte mit sudo ausführen."
    exit 1
fi

# --- System erkennen ---
. /etc/os-release
CODENAME="${VERSION_CODENAME:-unknown}"
ARCH="$(dpkg --print-architecture)"

if [ -f /boot/firmware/config.txt ]; then
    CONFIG="/boot/firmware/config.txt"
    NEW_BOOT=1     # Bookworm, Trixie
else
    CONFIG="/boot/config.txt"
    NEW_BOOT=0     # Buster, Bullseye
fi

echo "System:      ${PRETTY_NAME}"
echo "Codename:    ${CODENAME} (${ARCH})"
echo "Config:      ${CONFIG}"
echo ""

# --- Internet prüfen ---
if ! curl -fsS --max-time 15 -o /dev/null "${RAW}/install.sh"; then
    echo "FEHLER: Keine Verbindung zu GitHub. Ist der Pi online?"
    exit 1
fi

# ============================================================
# 1. Paketquellen reparieren (alte Versionen liegen im Legacy-Archiv)
# ============================================================
fix_legacy_sources() {
    local changed=0
    for SRC in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
        [ -f "$SRC" ] || continue
        if grep -q "raspbian.raspberrypi.org" "$SRC"; then
            cp "$SRC" "${SRC}.backup-$(date +%Y%m%d-%H%M%S)"
            sed -i 's|raspbian.raspberrypi.org|legacy.raspbian.org|g' "$SRC"
            echo "    Paketquelle umgestellt: ${SRC}"
            changed=1
        fi
    done
    return 0
}

apt_update() {
    # --allow-releaseinfo-change kennen erst neuere apt-Versionen
    apt-get update --allow-releaseinfo-change 2>/dev/null || apt-get update
}

info "[1/6] Prüfe Paketquellen..."
case "$CODENAME" in
    stretch|buster)
        echo "    Ältere Version erkannt - nutze Legacy-Archiv."
        fix_legacy_sources
        ;;
esac

if ! apt_update; then
    echo "    Update fehlgeschlagen - versuche Legacy-Archiv..."
    fix_legacy_sources
    apt_update || warn "apt-get update meldet weiterhin Fehler, versuche trotzdem weiter."
fi

# ============================================================
# 2. Pakete installieren
# ============================================================
info "[2/6] Installiere Pakete..."
apt-get install -y python3-pip python3-evdev python3-rpi.gpio i2c-tools curl

# pip-Flag nur verwenden, wenn pip es kennt (ab Bookworm nötig, Buster kennt es nicht)
PIP_FLAG=""
if pip3 install --help 2>/dev/null | grep -q "break-system-packages"; then
    PIP_FLAG="--break-system-packages"
fi

pip_install() {
    pip3 install $PIP_FLAG "$@"
}

# smbus2: erst als Systempaket, sonst über pip
if ! apt-get install -y python3-smbus2 2>/dev/null; then
    echo "    python3-smbus2 nicht im Archiv - installiere über pip."
    pip_install smbus2
fi

# evdev: Systempaket ist schon da, nur falls Import scheitert über pip nachziehen
python3 -c "import evdev" 2>/dev/null || pip_install evdev

# Hardware-PWM-Bibliothek
pip_install rpi-hardware-pwm || warn "rpi-hardware-pwm konnte nicht installiert werden (Dimmen ohne Funktion)."

# Kontrolle, ob alle Module importierbar sind
for MOD in smbus2 evdev RPi.GPIO rpi_hardware_pwm; do
    if python3 -c "import ${MOD}" 2>/dev/null; then
        echo "    OK: ${MOD}"
    else
        warn "Python-Modul ${MOD} fehlt."
    fi
done

# ============================================================
# 3. Dateien von GitHub holen
# ============================================================
info "[3/6] Lade Dateien von GitHub..."
for f in config.txt touch_driver.py touch.service; do
    curl -fsSL "${RAW}/${f}" -o "${TMP_DIR}/${f}"
    sed -i 's/\r$//' "${TMP_DIR}/${f}"
done

# ============================================================
# 4. config.txt ersetzen (mit Backup)
# ============================================================
info "[4/6] Schreibe ${CONFIG} ..."
BACKUP="${CONFIG}.backup-$(date +%Y%m%d-%H%M%S)"
cp "$CONFIG" "$BACKUP"
echo "    Backup der alten Config: ${BACKUP}"
cp "${TMP_DIR}/config.txt" "$CONFIG"

if [ "$NEW_BOOT" -eq 1 ]; then
    # Bookworm/Trixie: fkms aktivieren, sonst Blackscreen beim Booten
    sed -i 's/^#dtoverlay=vc4-fkms-v3d/dtoverlay=vc4-fkms-v3d/' "$CONFIG"
    echo "    ${CODENAME}: dtoverlay=vc4-fkms-v3d aktiviert."
fi

# ============================================================
# 5. Treiber installieren
# ============================================================
info "[5/6] Installiere Touch-Treiber nach ${INSTALL_DIR} ..."
mkdir -p "$INSTALL_DIR"
cp "${TMP_DIR}/touch_driver.py" "${INSTALL_DIR}/touch_driver.py"
chmod 755 "${INSTALL_DIR}/touch_driver.py"

# ============================================================
# 6. Autostart-Service einrichten
# ============================================================
info "[6/6] Richte Autostart-Service ein..."
systemctl stop touch.service 2>/dev/null || true
cp "${TMP_DIR}/touch.service" /etc/systemd/system/touch.service
systemctl daemon-reload
systemctl enable touch.service

echo ""
echo "=== Installation abgeschlossen! ==="
if [ "$NEW_BOOT" -eq 1 ]; then
    echo "Tipp: Für schönere Schrift 'lxappearance' starten und unter"
    echo "Schrift die Kantenglättung deaktivieren."
fi
echo "Fehlersuche nach dem Neustart: sudo journalctl -u touch.service -b"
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

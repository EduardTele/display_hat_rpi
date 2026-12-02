#!/bin/bash
# ============================================================
#  Installer / Updater: BT DPI-Touchscreen am Raspberry Pi (GPIO)
#  Aufruf (Erstinstallation UND Update):
#  curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | sudo bash
#
#  Unterstützt: Buster, Bullseye, Bookworm, Trixie (32 und 64 Bit)
# ============================================================
set -e

INSTALLER_VERSION="2.1.0"

GITHUB_USER="EduardTele"
REPO="display_hat_rpi"
BRANCH="main"
RAW="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO}/${BRANCH}"

INSTALL_DIR="/opt/touch-driver"
SERVICE_FILE="/etc/systemd/system/touch.service"
SETTINGS_FILE="/etc/touch-driver.conf"
AUTOSTART_FILE="/etc/xdg/autostart/touch-desktop-wake.desktop"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

info() { echo ">>> $*"; }
warn() { echo "    WARNUNG: $*"; }

echo "=== Touchscreen-Installer v${INSTALLER_VERSION} ==="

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

# Erstinstallation oder Update?
if [ -f "$SERVICE_FILE" ] && [ -f "${INSTALL_DIR}/touch_driver.py" ]; then
    FIRST_INSTALL=0
else
    FIRST_INSTALL=1
fi

echo "System:      ${PRETTY_NAME}"
echo "Codename:    ${CODENAME} (${ARCH})"
echo "Config:      ${CONFIG}"
if [ "$FIRST_INSTALL" -eq 1 ]; then
    echo "Modus:       Erstinstallation"
else
    echo "Modus:       Update"
fi
echo ""

# --- Internet prüfen ---
if ! curl -fsS --max-time 15 -o /dev/null "${RAW}/install.sh"; then
    echo "FEHLER: Keine Verbindung zu GitHub. Ist der Pi online?"
    exit 1
fi

# ============================================================
# Einstellungen Hintergrundbeleuchtung (bleiben bei Updates erhalten)
# ============================================================
read_setting() {   # read_setting KEY STANDARD
    local v=""
    [ -f "$SETTINGS_FILE" ] && v="$(sed -n "s/^$1=\(.*\)/\1/p" "$SETTINGS_FILE" | tail -n 1 | tr -d '"[:space:]')"
    echo "${v:-$2}"
}
CUR_DIM="$(read_setting DIM_ENABLED 1)"
CUR_TIMEOUT="$(read_setting DIM_TIMEOUT 60)"
CUR_DESKTOP="$(read_setting DESKTOP_WAKE 1)"

HAS_TTY=0
if [ -e /dev/tty ] && { true < /dev/tty; } 2>/dev/null; then
    HAS_TTY=1
fi

ask_yes_no() {     # ask_yes_no "Frage" STANDARD(1/0)  -> gibt 1 oder 0 aus
    local def="$2" hint a
    if [ "$def" = "1" ]; then hint="J/n"; else hint="j/N"; fi
    while true; do
        read -r -p "$1 [$hint]: " a < /dev/tty 2>/dev/tty || a=""
        case "$a" in
            "")             echo "$def"; return ;;
            j|J|ja|Ja|y|Y)  echo 1; return ;;
            n|N|nein|Nein)  echo 0; return ;;
        esac
        echo "  Bitte j oder n eingeben." > /dev/tty
    done
}

ask_seconds() {    # ask_seconds "Frage" STANDARD
    local a
    while true; do
        read -r -p "$1 [$2]: " a < /dev/tty 2>/dev/tty || a=""
        if [ -z "$a" ]; then echo "$2"; return; fi
        if [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" -ge 5 ] && [ "$a" -le 86400 ]; then
            echo "$a"; return
        fi
        echo "  Bitte eine Zahl zwischen 5 und 86400 eingeben." > /dev/tty
    done
}

NEW_DIM="$CUR_DIM"; NEW_TIMEOUT="$CUR_TIMEOUT"; NEW_DESKTOP="$CUR_DESKTOP"
if [ "$HAS_TTY" -eq 1 ]; then
    {
        echo "=== Einstellungen Hintergrundbeleuchtung ==="
        echo "Enter übernimmt die Vorauswahl (Wert in Klammern bzw. großer Buchstabe)."
        echo ""
    } > /dev/tty
    NEW_DIM="$(ask_yes_no "Automatisch dimmen, wenn das Gerät nicht benutzt wird?" "$CUR_DIM")"
    if [ "$NEW_DIM" = "1" ]; then
        NEW_TIMEOUT="$(ask_seconds "Nach wie vielen Sekunden ohne Eingabe dimmen?" "$CUR_TIMEOUT")"
        NEW_DESKTOP="$(ask_yes_no "Auch bei Aktivität im Desktop aufhellen (z. B. Maus über VNC, in allen Programmen)?" "$CUR_DESKTOP")"
    fi
    echo "" > /dev/tty
fi
if [ "$NEW_DIM" = "1" ]; then
    echo "Dimmen:      an, nach ${NEW_TIMEOUT} Sekunden"
    if [ "$NEW_DESKTOP" = "1" ]; then
        echo "Aufhellen:   Touch, Maus, Tastatur, Gamepad + Desktop/VNC"
    else
        echo "Aufhellen:   Touch, Maus, Tastatur, Gamepad (ohne Desktop/VNC)"
    fi
else
    echo "Dimmen:      aus (immer volle Helligkeit)"
fi
echo ""

# ============================================================
# 1. Paketquellen reparieren (alte Versionen liegen im Legacy-Archiv)
# ============================================================
fix_legacy_sources() {
    for SRC in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
        [ -f "$SRC" ] || continue
        if grep -q "raspbian.raspberrypi.org" "$SRC"; then
            cp "$SRC" "${SRC}.backup-$(date +%Y%m%d-%H%M%S)"
            sed -i 's|raspbian.raspberrypi.org|legacy.raspbian.org|g' "$SRC"
            echo "    Paketquelle umgestellt: ${SRC}"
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

# Für das Aufhellen bei Desktop-Aktivität (X11: xprintidle, Wayland: swayidle)
apt-get install -y xprintidle >/dev/null 2>&1 || warn "xprintidle nicht installierbar (nur für X11-Desktop nötig)."
if [ "$NEW_BOOT" -eq 1 ]; then
    apt-get install -y swayidle >/dev/null 2>&1 || warn "swayidle nicht installierbar (nur für Wayland-Desktop nötig)."
fi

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
for f in config.txt touch_driver.py touch.service desktop_wake.py; do
    curl -fsSL "${RAW}/${f}" -o "${TMP_DIR}/${f}"
    sed -i 's/\r$//' "${TMP_DIR}/${f}"
done

# ============================================================
# 4. config.txt zusammenführen
# ============================================================
# Die Display-Einstellungen stehen in einem markierten Block. Bei einem Update wird
# nur dieser Block erneuert. Alles außerhalb (z. B. disable_splash=1 vom Bootscreen
# oder eigene Ergänzungen) bleibt erhalten.
info "[4/6] Aktualisiere ${CONFIG} ..."
python3 - "$CONFIG" "${TMP_DIR}/config.txt" "$NEW_BOOT" "${TMP_DIR}/config.new" << 'PYEOF'
import sys

cfg_path, tpl_path, new_boot, out_path = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4]
BEGIN = "# >>> display_hat_rpi - automatisch verwaltet, bitte nicht von Hand ändern >>>"
END = "# <<< display_hat_rpi <<<"
# Einstellungen, die bei einer Erstinstallation aus der alten config.txt übernommen werden
KEEP_ON_FIRST_INSTALL = ("disable_splash",)
FKMS = "dtoverlay=vc4-fkms-v3d"

try:
    with open(cfg_path) as f:
        old = f.read().splitlines()
except FileNotFoundError:
    old = []
with open(tpl_path) as f:
    tpl = [l.rstrip() for l in f.read().splitlines()]

# fkms nur auf Bookworm/Trixie aktivieren
if new_boot:
    tpl = [FKMS if l.strip() == "#" + FKMS else l for l in tpl]
while tpl and not tpl[-1].strip():
    tpl.pop()
block = [BEGIN] + tpl + [END]

def is_setting(line):
    s = line.strip()
    return bool(s) and not s.startswith("#")

begin_idx = next((i for i, l in enumerate(old) if l.startswith("# >>> display_hat_rpi")), None)
end_idx = next((i for i, l in enumerate(old) if l.startswith("# <<< display_hat_rpi")), None)

kept = []
if begin_idx is not None and end_idx is not None and end_idx > begin_idx:
    # Update mit Markierung: nur den Block ersetzen
    mode = "update"
    before, after = old[:begin_idx], old[end_idx + 1:]
    kept = [l for l in before + after if is_setting(l)]
elif any(l.strip().startswith("dpi_output_format=") for l in old):
    # Altinstallation ohne Markierung: alles übernehmen, was nicht aus der Vorlage stammt
    mode = "migration"
    known = {l.strip() for l in tpl} | {FKMS, "#" + FKMS}
    kept = [l for l in old if is_setting(l) and l.strip() not in known]
    before = []
    after = ([""] + ["# Zusätzliche Einstellungen (beim Update übernommen)"] + kept) if kept else []
else:
    # Erstinstallation: Vorlage ersetzt die Standard-config, bekannte Fremd-Einstellungen bleiben
    mode = "neu"
    kept = [l for l in old if is_setting(l) and l.strip().split("=")[0] in KEEP_ON_FIRST_INSTALL]
    before = []
    after = ([""] + kept) if kept else []

new = before + block + after
with open(out_path, "w") as f:
    f.write("\n".join(new).rstrip("\n") + "\n")

print("    Modus: " + {"update": "Update (nur Display-Block erneuert)",
                       "migration": "Umstellung auf markierten Block",
                       "neu": "Erstinstallation"}[mode])
for l in kept:
    print("    Übernommen: " + l.strip())
PYEOF

CONFIG_CHANGED=0
if ! cmp -s "$CONFIG" "${TMP_DIR}/config.new"; then
    BACKUP="${CONFIG}.backup-$(date +%Y%m%d-%H%M%S)"
    cp "$CONFIG" "$BACKUP"
    cp "${TMP_DIR}/config.new" "$CONFIG"
    CONFIG_CHANGED=1
    echo "    Geändert. Backup der alten Config: ${BACKUP}"
else
    echo "    Keine Änderung nötig."
fi

# ============================================================
# 5. Treiber installieren
# ============================================================
info "[5/6] Touch-Treiber in ${INSTALL_DIR} ..."
DRIVER_CHANGED=0
mkdir -p "$INSTALL_DIR"
if ! cmp -s "${TMP_DIR}/touch_driver.py" "${INSTALL_DIR}/touch_driver.py"; then
    cp "${TMP_DIR}/touch_driver.py" "${INSTALL_DIR}/touch_driver.py"
    DRIVER_CHANGED=1
fi
chmod 755 "${INSTALL_DIR}/touch_driver.py"
DRIVER_VER="$(sed -n 's/^DRIVER_VERSION = "\(.*\)"/\1/p' "${INSTALL_DIR}/touch_driver.py")"
if [ "$DRIVER_CHANGED" -eq 1 ]; then
    echo "    Treiber aktualisiert (Version ${DRIVER_VER:-?})."
else
    echo "    Treiber ist aktuell (Version ${DRIVER_VER:-?})."
fi

# Einstellungen schreiben
{
    echo "# Einstellungen für den Touch-Treiber"
    echo "# Ändern: Installer erneut ausführen, oder hier ändern und danach"
    echo "#         sudo systemctl restart touch.service"
    echo "DIM_ENABLED=${NEW_DIM}"
    echo "DIM_TIMEOUT=${NEW_TIMEOUT}"
    echo "DESKTOP_WAKE=${NEW_DESKTOP}"
} > "${TMP_DIR}/touch-driver.conf"
SETTINGS_CHANGED=0
if ! cmp -s "${TMP_DIR}/touch-driver.conf" "$SETTINGS_FILE"; then
    cp "${TMP_DIR}/touch-driver.conf" "$SETTINGS_FILE"
    chmod 644 "$SETTINGS_FILE"
    SETTINGS_CHANGED=1
    echo "    Einstellungen gespeichert: ${SETTINGS_FILE}"
fi

# Desktop-Hilfsprogramm (meldet Aktivität im Desktop, auch über VNC)
HELPER_NEW=0
[ -f "${INSTALL_DIR}/desktop_wake.py" ] || HELPER_NEW=1
cp "${TMP_DIR}/desktop_wake.py" "${INSTALL_DIR}/desktop_wake.py"
chmod 755 "${INSTALL_DIR}/desktop_wake.py"
mkdir -p "$(dirname "$AUTOSTART_FILE")"
{
    echo "[Desktop Entry]"
    echo "Type=Application"
    echo "Name=Touch Desktop-Wake"
    echo "Comment=Meldet Desktop-Aktivität an den Touch-Treiber"
    echo "Exec=python3 ${INSTALL_DIR}/desktop_wake.py"
    echo "NoDisplay=true"
    echo "X-GNOME-Autostart-enabled=true"
} > "$AUTOSTART_FILE"
chmod 644 "$AUTOSTART_FILE"
# labwc (Bookworm/Trixie): falls dessen Autostart die XDG-Autostart-Dateien nicht startet
LABWC_AUTOSTART="/etc/xdg/labwc/autostart"
if [ -f "$LABWC_AUTOSTART" ] && ! grep -q "xdg-autostart\|desktop_wake" "$LABWC_AUTOSTART"; then
    echo "python3 ${INSTALL_DIR}/desktop_wake.py &" >> "$LABWC_AUTOSTART"
fi

# ============================================================
# 6. Autostart-Service einrichten
# ============================================================
info "[6/6] Autostart-Service ..."
SERVICE_CHANGED=0
if ! cmp -s "${TMP_DIR}/touch.service" "$SERVICE_FILE"; then
    cp "${TMP_DIR}/touch.service" "$SERVICE_FILE"
    SERVICE_CHANGED=1
    systemctl daemon-reload
fi
systemctl enable touch.service >/dev/null 2>&1 || systemctl enable touch.service

echo ""
echo "=== Fertig! ==="

# Neustart nur, wenn er wirklich nötig ist
if [ "$FIRST_INSTALL" -eq 1 ] || [ "$CONFIG_CHANGED" -eq 1 ] || [ "$HELPER_NEW" -eq 1 ]; then
    if [ "$FIRST_INSTALL" -eq 1 ] && [ "$NEW_BOOT" -eq 1 ]; then
        echo "Tipp: Für schönere Schrift 'lxappearance' starten und unter"
        echo "Schrift die Kantenglättung deaktivieren."
    fi
    echo "Die Änderungen werden erst nach einem Neustart aktiv."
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
elif [ "$DRIVER_CHANGED" -eq 1 ] || [ "$SERVICE_CHANGED" -eq 1 ] || [ "$SETTINGS_CHANGED" -eq 1 ]; then
    systemctl restart touch.service
    echo "Treiber wurde mit den aktuellen Einstellungen neu gestartet. Ein Neustart des Pi ist nicht nötig."
else
    echo "Alles ist bereits aktuell. Ein Neustart ist nicht nötig."
fi

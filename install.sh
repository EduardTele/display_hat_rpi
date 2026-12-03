#!/bin/bash
# ============================================================
#  Installer / Updater: BT DPI-Touchscreen am Raspberry Pi (GPIO)
#  Aufruf (Erstinstallation UND Update):
#  curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | bash
#
#  Unterstützt: Buster, Bullseye, Bookworm, Trixie (32 und 64 Bit)
# ============================================================

INSTALLER_VERSION="3.2.0"

GITHUB_USER="EduardTele"
REPO="display_hat_rpi"
BRANCH="main"
RAW="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO}/${BRANCH}"
SELF_URL="${RAW}/install.sh"

INSTALL_DIR="/opt/touch-driver"
SERVICE_FILE="/etc/systemd/system/touch.service"
SETTINGS_FILE="/etc/touch-driver.conf"
AUTOSTART_FILE="/etc/xdg/autostart/touch-desktop-wake.desktop"

# Standardwerte (Schnellinstallation)
DEF_DIM=1          # automatisch dimmen
DEF_TIMEOUT=60     # Sekunden bis zum Dimmen
DEF_MAX=76         # volle Helligkeit in %
DEF_DIMB=32        # gedimmte Helligkeit in %
DEF_DESKTOP=1      # Aufhellen bei Desktop-/VNC-Aktivität

# Aufruf:
#   ohne Argumente                    -> Menü (läuft ohne Root-Rechte)
#   --install <einstellungen> <ordner> -> Installation mit Root-Rechten (vom Menü per sudo gestartet)
# Hintergrund: Ab Bookworm nutzt sudo "use_pty". Ein whiptail-Menü unter sudo nimmt dann
# bei "curl | ..." keine Tasten an. Deshalb läuft das Menü ohne sudo.
MODE="${1:-menu}"

info() { echo ">>> $*"; }
warn() { echo "    WARNUNG: $*"; }

read_setting() {   # read_setting DATEI KEY STANDARD
    local v=""
    [ -f "$1" ] && v="$(sed -n "s/^$2=\(.*\)/\1/p" "$1" | tail -n 1 | tr -d '"[:space:]')"
    echo "${v:-$3}"
}

if [ "$MODE" != "--install" ]; then
# ============================================================
# MENÜ
# ============================================================
. /etc/os-release

sudo_uses_pty() {
    grep -Eqs '^[[:space:]]*Defaults[[:space:]].*!use_pty' /etc/sudoers /etc/sudoers.d/* && return 1
    grep -Eqs '^[[:space:]]*Defaults[[:space:]].*use_pty' /etc/sudoers /etc/sudoers.d/* && return 0
    local v
    v="$(sudo -V 2>/dev/null | sed -n '1s/^Sudo version \([0-9.]*\).*/\1/p')"
    [ -n "$v" ] && [ "$(printf '%s\n%s\n' "1.9.14" "$v" | sort -V | head -n1)" = "1.9.14" ]
}

HAS_TTY=0
if [ -e /dev/tty ] && { true < /dev/tty; } 2>/dev/null; then
    HAS_TTY=1
fi

# Alter Aufruf "curl | sudo bash" auf Systemen mit use_pty: das Menü würde keine Tasten
# annehmen. Statt eines Ersatzmenüs den richtigen Befehl zeigen.
if [ "$HAS_TTY" -eq 1 ] && [ "$EUID" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ ! -t 0 ] && sudo_uses_pty; then
    echo ""
    echo "Bitte den Installer ohne sudo starten (das Skript holt sich die Rechte selbst):"
    echo ""
    echo "    curl -sSL ${SELF_URL} | bash"
    echo ""
    exit 1
fi

# Eigene Datei für den Root-Teil
WORK="$(mktemp -d /tmp/touch-setup.XXXXXX)"
chmod 755 "$WORK"
trap 'rm -rf "$WORK"' EXIT
if [ -f "$0" ] && head -n 3 "$0" 2>/dev/null | grep -q "BT DPI-Touchscreen"; then
    SELF_FILE="$(readlink -f "$0")"
else
    SELF_FILE="${WORK}/install.sh"
    if ! curl -fsSL "${SELF_URL}?nocache=$(date +%s%N)" -o "$SELF_FILE"; then
        echo "FEHLER: Keine Verbindung zu GitHub. Ist der Pi online?"
        exit 1
    fi
    chmod 644 "$SELF_FILE"
fi

if [ "$EUID" -eq 0 ]; then
    AS_ROOT=()
else
    AS_ROOT=(sudo)
    if ! sudo -n true 2>/dev/null; then
        echo "Für die Installation werden Administratorrechte benötigt."
        sudo -v < /dev/tty || { echo "FEHLER: Keine sudo-Rechte."; exit 1; }
    fi
fi

# Bedienoberfläche: dialog (auch per Maus/Touch bedienbar), sonst whiptail
if [ "$HAS_TTY" -eq 1 ] && ! command -v dialog >/dev/null 2>&1; then
    echo "Menü wird vorbereitet ..."
    "${AS_ROOT[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dialog < /dev/null > /dev/null 2>&1 || true
fi
UI="text"
if [ "$HAS_TTY" -eq 1 ]; then
    if command -v dialog >/dev/null 2>&1; then
        UI="dialog"
    elif command -v whiptail >/dev/null 2>&1; then
        UI="whiptail"
    fi
fi

# Aktuelle Werte: gespeicherte Einstellungen oder Standard
HAS_SAVED=0
[ -f "$SETTINGS_FILE" ] && HAS_SAVED=1
load_saved() {
    S_DIM="$(read_setting "$SETTINGS_FILE" DIM_ENABLED "$DEF_DIM")"
    S_TIMEOUT="$(read_setting "$SETTINGS_FILE" DIM_TIMEOUT "$DEF_TIMEOUT")"
    S_MAX="$(read_setting "$SETTINGS_FILE" MAX_BRIGHTNESS "$DEF_MAX")"
    S_DIMB="$(read_setting "$SETTINGS_FILE" DIM_BRIGHTNESS "$DEF_DIMB")"
    S_DESKTOP="$(read_setting "$SETTINGS_FILE" DESKTOP_WAKE "$DEF_DESKTOP")"
}
load_defaults() {
    S_DIM="$DEF_DIM"; S_TIMEOUT="$DEF_TIMEOUT"; S_MAX="$DEF_MAX"; S_DIMB="$DEF_DIMB"; S_DESKTOP="$DEF_DESKTOP"
}
load_saved

onoff() { [ "$1" = "1" ] && echo "an" || echo "aus"; }

summary() {
    if [ "$S_DIM" = "1" ]; then
        echo "Dimmen nach ${S_TIMEOUT} s | Helligkeit ${S_MAX} % / gedimmt ${S_DIMB} % | Desktop/VNC: $(onoff "$S_DESKTOP")"
    else
        echo "Kein Dimmen | Helligkeit ${S_MAX} %"
    fi
}

# ---------- Eingabe-Bausteine (dialog, whiptail oder Text) ----------
TITLE="Touchscreen-Installer v${INSTALLER_VERSION}"
MENU_DEFAULT=""    # Eintrag, auf dem die Markierung stehen soll

ui_menu() {   # ui_menu "Text" "Zurück-Beschriftung" tag1 item1 tag2 item2 ...  -> gewählter tag
    local text="$1" back="$2"; shift 2
    local def=()
    [ -n "$MENU_DEFAULT" ] && def=(--default-item "$MENU_DEFAULT")
    case "$UI" in
        dialog)
            dialog --title "$TITLE" --ok-label "Auswählen" --cancel-label "$back" "${def[@]}" \
                --menu "$text" 22 76 10 "$@" 3>&1 1>&2 2>&3 < /dev/tty || echo "0" ;;
        whiptail)
            whiptail --title "$TITLE" --ok-button "Auswählen" --cancel-button "$back" "${def[@]}" \
                --menu "$text" 22 76 10 "$@" 3>&1 1>&2 2>&3 < /dev/tty || echo "0" ;;
        *)
            {
                echo ""
                echo "=== ${TITLE} ==="
                echo -e "$text"
                echo ""
                while [ $# -gt 0 ]; do printf "  %s) %s\n" "$1" "$2"; shift 2; done
                echo ""
            } > /dev/tty
            local c
            read -r -p "Auswahl: " c < /dev/tty 2>/dev/tty || c="0"
            echo "$c" | tr '[:lower:]' '[:upper:]' ;;
    esac
}

ui_message() {
    case "$UI" in
        dialog)   dialog --title "$TITLE" --msgbox "$1" 10 70 < /dev/tty > /dev/tty 2>&1 ;;
        whiptail) whiptail --title "$TITLE" --msgbox "$1" 10 70 < /dev/tty > /dev/tty 2>&1 ;;
        *)        echo "  $1" > /dev/tty ;;
    esac
}

ui_yesno() {   # 0 = Ja, 1 = Nein
    case "$UI" in
        dialog)   dialog --title "$TITLE" --yes-label "Ja" --no-label "Nein" --yesno "$1" 9 64 < /dev/tty > /dev/tty 2>&1 ;;
        whiptail) whiptail --title "$TITLE" --yes-button "Ja" --no-button "Nein" --yesno "$1" 9 64 < /dev/tty > /dev/tty 2>&1 ;;
        *)        local a; read -r -p "$1 [J/n] " a < /dev/tty 2>/dev/tty || a="j"; [[ ! "$a" =~ ^[nN] ]] ;;
    esac
}

ui_number() {  # ui_number "Frage" AKTUELL MIN MAX -> Zahl (Eingabe über Tastatur)
    local q="$1" cur="$2" min="$3" max="$4" a
    while true; do
        case "$UI" in
            dialog)
                a="$(dialog --title "$TITLE" --ok-label "OK" --cancel-label "Zurück" \
                    --inputbox "$q\n\nErlaubt: ${min} bis ${max}" 12 70 "$cur" 3>&1 1>&2 2>&3 < /dev/tty)" || { echo "$cur"; return; } ;;
            whiptail)
                a="$(whiptail --title "$TITLE" --inputbox "$q\n\nErlaubt: ${min} bis ${max}" 12 70 "$cur" 3>&1 1>&2 2>&3 < /dev/tty)" || { echo "$cur"; return; } ;;
            *)
                read -r -p "$q (${min}-${max}) [${cur}]: " a < /dev/tty 2>/dev/tty || a=""
                [ -z "$a" ] && { echo "$cur"; return; } ;;
        esac
        if [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" -ge "$min" ] && [ "$a" -le "$max" ]; then
            echo "$a"; return
        fi
        ui_message "Bitte eine ganze Zahl zwischen ${min} und ${max} eingeben."
    done
}

# Zahl aus einer Liste antippen; "Eigener Wert" öffnet ein Eingabefeld
ui_pick() {    # ui_pick "Frage" AKTUELL EINHEIT MIN MAX wert1 wert2 ...
    local q="$1" cur="$2" unit="$3" min="$4" max="$5"; shift 5
    local items=() v found=0
    for v in "$@"; do
        [ "$v" -lt "$min" ] || [ "$v" -gt "$max" ] && continue
        if [ "$v" = "$cur" ]; then
            items+=("$v" "${v} ${unit}   (aktuell)"); found=1
        else
            items+=("$v" "${v} ${unit}")
        fi
    done
    [ "$found" -eq 0 ] && items=("$cur" "${cur} ${unit}   (aktuell)" "${items[@]}")
    items+=("E" "Eigener Wert ...")
    local saved_default="$MENU_DEFAULT" c
    MENU_DEFAULT="$cur"
    c="$(ui_menu "$q" "Zurück" "${items[@]}")"
    MENU_DEFAULT="$saved_default"
    case "$c" in
        E) ui_number "$q" "$cur" "$min" "$max" ;;
        0|"") echo "$cur" ;;
        *)  if [[ "$c" =~ ^[0-9]+$ ]]; then echo "$c"; else echo "$cur"; fi ;;
    esac
}

# ---------- Benutzerdefiniert ----------
custom_menu() {
    local c
    MENU_DEFAULT=""
    while true; do
        local na=""
        [ "$S_DIM" = "1" ] || na="  (Dimmen aus)"
        c="$(ui_menu "Einstellungen anpassen - Eintrag antippen zum Ändern.\n\n$(summary)" "Zurück" \
            "1" "$(printf '%-30s %s' 'Automatisch dimmen' "$(onoff "$S_DIM")")" \
            "2" "$(printf '%-30s %s' 'Dimmen nach' "${S_TIMEOUT} Sekunden${na}")" \
            "3" "$(printf '%-30s %s' 'Volle Helligkeit' "${S_MAX} %")" \
            "4" "$(printf '%-30s %s' 'Gedimmte Helligkeit' "${S_DIMB} %${na}")" \
            "5" "$(printf '%-30s %s' 'Aufhellen bei Desktop/VNC' "$(onoff "$S_DESKTOP")${na}")" \
            "6" "Standardwerte wiederherstellen" \
            "I" ">> Installieren mit diesen Einstellungen" \
            "0" "Zurück zum Hauptmenü")"
        MENU_DEFAULT="$c"
        case "$c" in
            1) [ "$S_DIM" = "1" ] && S_DIM=0 || S_DIM=1 ;;
            2) S_TIMEOUT="$(ui_pick "Nach wie vielen Sekunden ohne Eingabe soll gedimmt werden?" \
                   "$S_TIMEOUT" "Sekunden" 5 86400 15 30 60 120 180 300 600 1800 3600)" ;;
            3) S_MAX="$(ui_pick "Volle Helligkeit:" "$S_MAX" "%" 5 100 100 90 80 76 70 60 50 40)"
               if [ "$S_DIMB" -gt "$S_MAX" ]; then
                   S_DIMB="$S_MAX"
                   ui_message "Die gedimmte Helligkeit wurde auf ${S_MAX} % gesenkt, damit sie nicht heller als die volle Helligkeit ist."
               fi ;;
            4) S_DIMB="$(ui_pick "Gedimmte Helligkeit (höchstens ${S_MAX} %):" "$S_DIMB" "%" 0 "$S_MAX" \
                   60 50 40 32 25 20 10 5 0)" ;;
            5) [ "$S_DESKTOP" = "1" ] && S_DESKTOP=0 || S_DESKTOP=1 ;;
            6) load_defaults; ui_message "Standardwerte wiederhergestellt:\n$(summary)" ;;
            I) MENU_DEFAULT=""; return 0 ;;
            0|"") MENU_DEFAULT=""; return 1 ;;
        esac
    done
}

term_size() {
    local sz
    sz="$(stty size < /dev/tty 2>/dev/null)"
    TERM_ROWS="${sz%% *}"; TERM_COLS="${sz##* }"
    [[ "$TERM_ROWS" =~ ^[0-9]+$ ]] || TERM_ROWS=24
    [[ "$TERM_COLS" =~ ^[0-9]+$ ]] || TERM_COLS=80
}

# ---------- Installation starten ----------
run_install() {
    local conf="${WORK}/settings.conf" rc
    {
        echo "DIM_ENABLED=${S_DIM}"
        echo "DIM_TIMEOUT=${S_TIMEOUT}"
        echo "MAX_BRIGHTNESS=${S_MAX}"
        echo "DIM_BRIGHTNESS=${S_DIMB}"
        echo "DESKTOP_WAKE=${S_DESKTOP}"
    } > "$conf"
    chmod 644 "$conf"
    if [ "$UI" = "dialog" ]; then
        # Ausgabe in einem Fenster mit OK-Knopf (antippbar)
        term_size
        { "${AS_ROOT[@]}" bash "$SELF_FILE" --install "$conf" "$WORK" < /dev/null; echo "$?" > "${WORK}/.rc"; } 2>&1 \
            | dialog --input-fd 3 --title "Installation" --ok-label "OK" \
                --programbox "$(( TERM_ROWS - 2 ))" "$(( TERM_COLS - 4 ))" 3< /dev/tty 2>/dev/null
        rc="$(cat "${WORK}/.rc" 2>/dev/null || echo 1)"
    else
        [ "$UI" = "whiptail" ] && clear
        "${AS_ROOT[@]}" bash "$SELF_FILE" --install "$conf" "$WORK" < /dev/null
        rc=$?
        echo ""
    fi
    if [ "$rc" -ne 0 ]; then
        ui_message "Die Installation ist mit einem Fehler abgebrochen.\nBitte die Meldungen prüfen und erneut versuchen."
        [ "$UI" = "dialog" ] && clear
        echo "Installation fehlgeschlagen (Code $rc)."
        return "$rc"
    fi
    if [ -f "${WORK}/reboot" ]; then
        if [ "$HAS_TTY" -eq 0 ] || ui_yesno "Installation abgeschlossen.\n\nDie Änderungen werden erst nach einem Neustart aktiv.\nJetzt neu starten?"; then
            [ "$UI" = "dialog" ] && clear
            echo "Starte neu..."
            "${AS_ROOT[@]}" reboot
        else
            [ "$UI" = "dialog" ] && clear
            echo "Bitte später manuell neu starten: sudo reboot"
        fi
    else
        [ "$UI" = "dialog" ] && ui_message "Installation abgeschlossen.\nEin Neustart ist nicht nötig." && clear
        echo "Installation abgeschlossen."
    fi
    return 0
}

# Ohne Terminal (automatisiert): gespeicherte Einstellungen bzw. Standard installieren
if [ "$HAS_TTY" -eq 0 ]; then
    run_install
    exit $?
fi

# ---------- Hauptmenü ----------
while true; do
    if [ "$HAS_SAVED" -eq 1 ]; then
        load_saved
        CHOICE="$(ui_menu "System: ${PRETTY_NAME}\nInstalliert, aktuelle Einstellungen:\n$(summary)" "Beenden" \
            "1" "Update - gespeicherte Einstellungen behalten" \
            "2" "Schnellinstallation - Standardwerte (60 s, ${DEF_MAX} % / ${DEF_DIMB} %, alles an)" \
            "3" "Benutzerdefiniert - Einstellungen anpassen" \
            "0" "Beenden")"
        case "$CHOICE" in
            1) run_install; exit $? ;;
            2) load_defaults; run_install; exit $? ;;
            3) custom_menu && { run_install; exit $?; } ;;
            *) clear; echo "Beendet, nichts geändert."; exit 0 ;;
        esac
    else
        load_defaults
        CHOICE="$(ui_menu "System: ${PRETTY_NAME}\n\nWie soll installiert werden?" "Beenden" \
            "1" "Schnellinstallation - Standardwerte (60 s, ${DEF_MAX} % / ${DEF_DIMB} %, alles an)" \
            "2" "Benutzerdefiniert - Einstellungen anpassen" \
            "0" "Beenden")"
        case "$CHOICE" in
            1) run_install; exit $? ;;
            2) custom_menu && { run_install; exit $?; } ;;
            *) clear; echo "Beendet, nichts geändert."; exit 0 ;;
        esac
    fi
done
fi

# ============================================================
# INSTALLATION (mit Root-Rechten)
# ============================================================
set -e
SETTINGS_IN="${2:-}"
STATUS_DIR="${3:-}"

if [ "$EUID" -ne 0 ]; then
    echo "FEHLER: Die Installation braucht Root-Rechte."
    exit 1
fi

NEW_DIM="$(read_setting "$SETTINGS_IN" DIM_ENABLED "$DEF_DIM")"
NEW_TIMEOUT="$(read_setting "$SETTINGS_IN" DIM_TIMEOUT "$DEF_TIMEOUT")"
NEW_MAX="$(read_setting "$SETTINGS_IN" MAX_BRIGHTNESS "$DEF_MAX")"
NEW_DIMB="$(read_setting "$SETTINGS_IN" DIM_BRIGHTNESS "$DEF_DIMB")"
NEW_DESKTOP="$(read_setting "$SETTINGS_IN" DESKTOP_WAKE "$DEF_DESKTOP")"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== Touchscreen-Installer v${INSTALLER_VERSION} ==="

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
if [ "$NEW_DIM" = "1" ]; then
    echo "Helligkeit:  ${NEW_MAX} %, gedimmt ${NEW_DIMB} % nach ${NEW_TIMEOUT} s"
    echo "Desktop/VNC: $([ "$NEW_DESKTOP" = "1" ] && echo "hellt auf" || echo "hellt nicht auf")"
else
    echo "Helligkeit:  ${NEW_MAX} %, kein Dimmen"
fi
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
    curl -fsSL "${RAW}/${f}?nocache=$(date +%s%N)" -o "${TMP_DIR}/${f}"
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
    echo "MAX_BRIGHTNESS=${NEW_MAX}"
    echo "DIM_BRIGHTNESS=${NEW_DIMB}"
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
# Installierte Version für den Updater hinterlegen
write_version_marker() {
    local d="/var/lib/ewp-updater/versions"
    mkdir -p "$d" 2>/dev/null || return 0
    chmod 755 /var/lib/ewp-updater "$d" 2>/dev/null
    echo "$1" > "${d}/${GITHUB_USER}_${REPO}" 2>/dev/null && chmod 644 "${d}/${GITHUB_USER}_${REPO}"
    return 0
}
write_version_marker "$INSTALLER_VERSION"

echo "=== Fertig! ==="

# Neustart nur, wenn er wirklich nötig ist (das Menü fragt danach)
if [ "$FIRST_INSTALL" -eq 1 ] || [ "$CONFIG_CHANGED" -eq 1 ] || [ "$HELPER_NEW" -eq 1 ]; then
    if [ "$FIRST_INSTALL" -eq 1 ] && [ "$NEW_BOOT" -eq 1 ]; then
        echo "Tipp: Für schönere Schrift 'lxappearance' starten und unter"
        echo "Schrift die Kantenglättung deaktivieren."
    fi
    echo "Die Änderungen werden erst nach einem Neustart aktiv."
    echo "Fehlersuche nach dem Neustart: sudo journalctl -u touch.service -b"
    if [ -n "$STATUS_DIR" ] && [ -d "$STATUS_DIR" ]; then touch "${STATUS_DIR}/reboot"; fi
elif [ "$DRIVER_CHANGED" -eq 1 ] || [ "$SERVICE_CHANGED" -eq 1 ] || [ "$SETTINGS_CHANGED" -eq 1 ]; then
    systemctl restart touch.service
    echo "Treiber wurde mit den aktuellen Einstellungen neu gestartet. Ein Neustart des Pi ist nicht nötig."
else
    echo "Alles ist bereits aktuell. Ein Neustart ist nicht nötig."
fi

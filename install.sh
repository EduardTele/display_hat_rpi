#!/bin/bash
# ============================================================
#  Installer / Updater: BT DPI-Touchscreen am Raspberry Pi (GPIO)
#  Aufruf (Erstinstallation UND Update):
#  curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | bash
#
#  Unterstützt: Buster, Bullseye, Bookworm, Trixie (32 und 64 Bit)
# ============================================================

INSTALLER_VERSION="3.6.1"   # Ersatzwert - maßgeblich ist version.xml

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
DEF_ROT=0          # Ausrichtung: 0 = 0°, 1 = 90°, 2 = 180°, 3 = 270° (im Uhrzeigersinn)
DEF_OS=0           # Bildrand (Overscan) verwenden
DEF_OS_L=4; DEF_OS_R=4; DEF_OS_T=5; DEF_OS_B=5   # Bildrand in Pixeln

# Aufruf:
#   ohne Argumente                    -> Menü (läuft ohne Root-Rechte)
#   --gui                             -> gleich die grafische Einstellung öffnen (Desktop-Verknüpfung
#                                        "Display Konfigurieren", einmalig nach "Bildrand auf 0")
#                                        Übernimmt nur die Einstellungen, ohne Internet (--apply)
#   --rand                            -> wie --gui (älterer Name)
#   --apply <einstellungen> <ordner>  -> nur Einstellungen übernehmen, mit den Dateien aus
#                                        /opt/touch-driver/files (offline, ohne apt/Download)
#   --install <einstellungen> <ordner> -> Installation mit Root-Rechten (vom Menü per sudo gestartet)
# Hintergrund: Ab Bookworm nutzt sudo "use_pty". Ein whiptail-Menü unter sudo nimmt dann
# bei "curl | ..." keine Tasten an. Deshalb läuft das Menü ohne sudo.
MODE="${1:-menu}"
[ "$MODE" = "--gui" ] && MODE="--rand"

info() { echo ">>> $*"; }
warn() { echo "    WARNUNG: $*"; }

read_setting() {   # read_setting DATEI KEY STANDARD
    local v=""
    [ -f "$1" ] && v="$(sed -n "s/^$2=\(.*\)/\1/p" "$1" | tail -n 1 | tr -d '"[:space:]')"
    echo "${v:-$3}"
}

FILES_DIR="${INSTALL_DIR}/files"   # Kopie der Repo-Dateien für das Übernehmen ohne Internet

if [ "$MODE" != "--install" ] && [ "$MODE" != "--apply" ]; then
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

# Über die Verknüpfung "Display Konfigurieren" (--gui): nur Einstellungen übernehmen, ohne Internet
OFFLINE=0
if [ "$MODE" = "--rand" ]; then
    OFFLINE=1
    if [ ! -f "${FILES_DIR}/config.txt" ] || [ ! -f "${FILES_DIR}/display_settings.py" ]; then
        echo "Die Dateien für das Einstellen ohne Internet fehlen noch."
        echo "Bitte den Display-Treiber einmal über den Updater aktualisieren oder neu installieren."
        exit 1
    fi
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

# Maßgebliche Versionsnummer steht in version.xml im Repo
REPO_VERSION=""
[ "$OFFLINE" -eq 1 ] || REPO_VERSION="$(curl -fsSL --max-time 15 "${RAW}/version.xml?nocache=$(date +%s%N)" 2>/dev/null \
    | sed -n 's:.*<version>[[:space:]]*\([^<[:space:]]*\)[[:space:]]*</version>.*:\1:p' | head -n 1)"
[ -n "$REPO_VERSION" ] && INSTALLER_VERSION="$REPO_VERSION"
echo "$INSTALLER_VERSION" > "${WORK}/repo_version"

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
if [ "$HAS_TTY" -eq 1 ] && [ "$OFFLINE" -eq 0 ] && ! command -v dialog >/dev/null 2>&1; then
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
    S_ROT="$(read_setting "$SETTINGS_FILE" ROTATION "$DEF_ROT")"
    S_OS="$(read_setting "$SETTINGS_FILE" OVERSCAN "$DEF_OS")"
    S_OS_L="$(read_setting "$SETTINGS_FILE" OVERSCAN_LEFT "$DEF_OS_L")"
    S_OS_R="$(read_setting "$SETTINGS_FILE" OVERSCAN_RIGHT "$DEF_OS_R")"
    S_OS_T="$(read_setting "$SETTINGS_FILE" OVERSCAN_TOP "$DEF_OS_T")"
    S_OS_B="$(read_setting "$SETTINGS_FILE" OVERSCAN_BOTTOM "$DEF_OS_B")"
}
load_defaults() {
    S_DIM="$DEF_DIM"; S_TIMEOUT="$DEF_TIMEOUT"; S_MAX="$DEF_MAX"; S_DIMB="$DEF_DIMB"; S_DESKTOP="$DEF_DESKTOP"
    S_ROT="$DEF_ROT"; S_OS="$DEF_OS"; S_OS_L="$DEF_OS_L"; S_OS_R="$DEF_OS_R"; S_OS_T="$DEF_OS_T"; S_OS_B="$DEF_OS_B"
}
load_saved

onoff() { [ "$1" = "1" ] && echo "an" || echo "aus"; }

rot_text() { echo "$(( ${1:-0} * 90 ))°"; }
os_text() {
    if [ "$S_OS" = "1" ]; then
        echo "links ${S_OS_L}, rechts ${S_OS_R}, oben ${S_OS_T}, unten ${S_OS_B} px"
    else
        echo "aus"
    fi
}

summary() {
    if [ "$S_DIM" = "1" ]; then
        echo "Dimmen nach ${S_TIMEOUT} s | Helligkeit ${S_MAX} % / gedimmt ${S_DIMB} % | Desktop/VNC: $(onoff "$S_DESKTOP")"
    else
        echo "Kein Dimmen | Helligkeit ${S_MAX} %"
    fi
    echo "Ausrichtung $(rot_text "$S_ROT") | Bildrand: $(os_text)"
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
                --menu "$text" 22 76 10 "$@" 3>&1 1>&2 2>&3 < /dev/tty || echo "" ;;
        whiptail)
            whiptail --title "$TITLE" --ok-button "Auswählen" --cancel-button "$back" "${def[@]}" \
                --menu "$text" 22 76 10 "$@" 3>&1 1>&2 2>&3 < /dev/tty || echo "" ;;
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
            read -r -p "Auswahl: " c < /dev/tty 2>/dev/tty || c=""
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
        "") echo "$cur" ;;
        *)  if [[ "$c" =~ ^[0-9]+$ ]]; then echo "$c"; else echo "$cur"; fi ;;
    esac
}

rotation_menu() {
    local c saved="$MENU_DEFAULT"
    MENU_DEFAULT="R${S_ROT}"
    c="$(ui_menu "Ausrichtung des Bildes (im Uhrzeigersinn gedreht).\nDie Touch-Eingabe wird automatisch mitgedreht." "Zurück" \
        "R0" "0°     normal (Querformat)" \
        "R1" "90°    Hochformat, nach rechts gedreht" \
        "R2" "180°   auf dem Kopf" \
        "R3" "270°   Hochformat, nach links gedreht")"
    MENU_DEFAULT="$saved"
    case "$c" in
        R[0-3]) S_ROT="${c#R}" ;;
    esac
}

overscan_menu() {
    local c saved="$MENU_DEFAULT"
    MENU_DEFAULT=""
    while true; do
        c="$(ui_menu "Bildrand (Overscan): rückt das Bild vom Rand ab, falls es am Display\nabgeschnitten ist. Werte in Pixeln." "Zurück" \
            "1" "$(printf '%-24s %s' 'Bildrand verwenden' "$(onoff "$S_OS")")" \
            "2" "$(printf '%-24s %s' 'Links' "${S_OS_L} px")" \
            "3" "$(printf '%-24s %s' 'Rechts' "${S_OS_R} px")" \
            "4" "$(printf '%-24s %s' 'Oben' "${S_OS_T} px")" \
            "5" "$(printf '%-24s %s' 'Unten' "${S_OS_B} px")" \
            "0" "Fertig")"
        MENU_DEFAULT="$c"
        case "$c" in
            1) [ "$S_OS" = "1" ] && S_OS=0 || S_OS=1 ;;
            2) S_OS_L="$(ui_pick "Bildrand links:" "$S_OS_L" "px" 0 200 0 2 4 5 8 10 15 20 30 40)"; S_OS=1 ;;
            3) S_OS_R="$(ui_pick "Bildrand rechts:" "$S_OS_R" "px" 0 200 0 2 4 5 8 10 15 20 30 40)"; S_OS=1 ;;
            4) S_OS_T="$(ui_pick "Bildrand oben:" "$S_OS_T" "px" 0 200 0 2 4 5 8 10 15 20 30 40)"; S_OS=1 ;;
            5) S_OS_B="$(ui_pick "Bildrand unten:" "$S_OS_B" "px" 0 200 0 2 4 5 8 10 15 20 30 40)"; S_OS=1 ;;
            *) MENU_DEFAULT="$saved"; return ;;
        esac
    done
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
            "6" "$(printf '%-30s %s' 'Bildschirm-Ausrichtung' "$(rot_text "$S_ROT")")" \
            "7" "$(printf '%-30s %s' 'Bildrand (Overscan)' "$(os_text)")" \
            "8" "Standardwerte wiederherstellen" \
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
            6) rotation_menu ;;
            7) overscan_menu ;;
            8) load_defaults; ui_message "Standardwerte wiederhergestellt:\n$(summary)" ;;
            I) MENU_DEFAULT=""; return 0 ;;
            0|"") MENU_DEFAULT=""; return 1 ;;
        esac
    done
}

# ---------- Benutzerdefiniert grafisch (wenn ein Desktop da ist) ----------
# display_settings.py: Bildrand mit Rahmen und +/-, Helligkeit mit Live-Vorschau,
# Dimmen und Ausrichtung. Ohne Desktop (z. B. SSH) bleibt das Textmenü.
GUI_FILE=""
gui_prepare() {
    [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || return 1
    if [ "$OFFLINE" -eq 0 ] && ! python3 -c "import tkinter" 2>/dev/null; then
        echo "Grafische Einstellungen werden vorbereitet (python3-tk) ..."
        "${AS_ROOT[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3-tk < /dev/null > /dev/null 2>&1
        python3 -c "import tkinter" 2>/dev/null || return 1
    fi
    if [ -z "$GUI_FILE" ]; then
        if [ -f "$(dirname "$SELF_FILE")/display_settings.py" ] && [ "$SELF_FILE" != "${WORK}/install.sh" ]; then
            GUI_FILE="$(dirname "$SELF_FILE")/display_settings.py"
        else
            GUI_FILE="${WORK}/display_settings.py"
            curl -fsSL "${RAW}/display_settings.py?nocache=$(date +%s%N)" -o "$GUI_FILE" || { GUI_FILE=""; return 1; }
            sed -i 's/\r$//' "$GUI_FILE"
        fi
    fi
    # Live-Vorschau der Helligkeit braucht den neuen Treiber: läuft noch ein alter, nur ihn erneuern
    python3 -c "import tkinter" 2>/dev/null || return 1
    if [ "$OFFLINE" -eq 0 ] && systemctl is-active --quiet touch.service 2>/dev/null && [ -f "${INSTALL_DIR}/touch_driver.py" ] \
        && ! grep -q "PREVIEW_FILE" "${INSTALL_DIR}/touch_driver.py"; then
        echo "Touch-Treiber wird für die Live-Vorschau der Helligkeit aktualisiert ..."
        if curl -fsSL "${RAW}/touch_driver.py?nocache=$(date +%s%N)" -o "${WORK}/touch_driver.py" \
            && grep -q "PREVIEW_FILE" "${WORK}/touch_driver.py"; then
            sed -i 's/\r$//' "${WORK}/touch_driver.py"
            "${AS_ROOT[@]}" install -m 755 "${WORK}/touch_driver.py" "${INSTALL_DIR}/touch_driver.py" \
                && "${AS_ROOT[@]}" systemctl restart touch.service && sleep 2
        fi
    fi
    return 0
}

panel_size() {   # Breite und Höhe des Panels aus hdmi_timings der config.txt
    local cfg=/boot/config.txt t
    [ -f /boot/firmware/config.txt ] && cfg=/boot/firmware/config.txt
    t="$(sed -n 's/^[[:space:]]*hdmi_timings[[:space:]]*=[[:space:]]*//p' "$cfg" 2>/dev/null | tail -n 1)"
    set -- $t
    PANEL_W="${1:-800}"; PANEL_H="${6:-480}"
}

current_overscan() {   # Bildrand, der seit dem Start wirklich aktiv ist -> CUR_OS, CUR_L/R/T/B
    local v
    CUR_OS=0; CUR_L=0; CUR_R=0; CUR_T=0; CUR_B=0
    if [ -f /boot/firmware/config.txt ]; then
        # Bookworm/Trixie: margins aus der Kernel-Befehlszeile
        v="$(tr ' ' '\n' < /proc/cmdline | grep -m 1 '^video=.*margin_')"
        [ -n "$v" ] || return 0
        CUR_L="$(echo "$v" | sed -n 's/.*margin_left=\([0-9]*\).*/\1/p')"
        CUR_R="$(echo "$v" | sed -n 's/.*margin_right=\([0-9]*\).*/\1/p')"
        CUR_T="$(echo "$v" | sed -n 's/.*margin_top=\([0-9]*\).*/\1/p')"
        CUR_B="$(echo "$v" | sed -n 's/.*margin_bottom=\([0-9]*\).*/\1/p')"
    elif command -v vcgencmd >/dev/null 2>&1 && vcgencmd get_config disable_overscan >/dev/null 2>&1; then
        # Buster/Bullseye: was die Firmware beim Start gelesen hat
        [ "$(vcgencmd get_config disable_overscan | cut -d= -f2)" = "1" ] && return 0
        CUR_L="$(vcgencmd get_config overscan_left | cut -d= -f2)"
        CUR_R="$(vcgencmd get_config overscan_right | cut -d= -f2)"
        CUR_T="$(vcgencmd get_config overscan_top | cut -d= -f2)"
        CUR_B="$(vcgencmd get_config overscan_bottom | cut -d= -f2)"
    else
        [ "$(read_setting "$SETTINGS_FILE" OVERSCAN 0)" = "1" ] || return 0
        CUR_L="$(read_setting "$SETTINGS_FILE" OVERSCAN_LEFT 0)"
        CUR_R="$(read_setting "$SETTINGS_FILE" OVERSCAN_RIGHT 0)"
        CUR_T="$(read_setting "$SETTINGS_FILE" OVERSCAN_TOP 0)"
        CUR_B="$(read_setting "$SETTINGS_FILE" OVERSCAN_BOTTOM 0)"
    fi
    for v in CUR_L CUR_R CUR_T CUR_B; do
        [[ "${!v}" =~ ^[0-9]+$ ]] || printf -v "$v" '%s' 0
    done
    CUR_OS=1
}

custom_gui() {   # 0 = übernehmen, 1 = abgebrochen, 2 = grafisch nicht möglich
    local in="${WORK}/gui_in.conf" out="${WORK}/gui_out.conf" rc installed=0
    gui_prepare || return 2
    panel_size
    current_overscan
    [ "$HAS_SAVED" -eq 1 ] && [ -f "${INSTALL_DIR}/touch_driver.py" ] && installed=1
    {
        echo "DIM_ENABLED=${S_DIM}"
        echo "DIM_TIMEOUT=${S_TIMEOUT}"
        echo "MAX_BRIGHTNESS=${S_MAX}"
        echo "DIM_BRIGHTNESS=${S_DIMB}"
        echo "DESKTOP_WAKE=${S_DESKTOP}"
        echo "ROTATION=${S_ROT}"
        echo "CURRENT_ROTATION=$(read_setting "$SETTINGS_FILE" ROTATION 0)"
        echo "OVERSCAN=${CUR_OS}"
        echo "OVERSCAN_LEFT=${CUR_L}"
        echo "OVERSCAN_RIGHT=${CUR_R}"
        echo "OVERSCAN_TOP=${CUR_T}"
        echo "OVERSCAN_BOTTOM=${CUR_B}"
        echo "PANEL_W=${PANEL_W}"
        echo "PANEL_H=${PANEL_H}"
        echo "INSTALLED=${installed}"
        echo "DEF_DIM=${DEF_DIM}"
        echo "DEF_MAX=${DEF_MAX}"
        echo "DEF_TIMEOUT=${DEF_TIMEOUT}"
        echo "DEF_DIMB=${DEF_DIMB}"
    } > "$in"
    rm -f "$out"
    [ "$UI" = "dialog" ] && clear
    echo "Die Einstellungen sind im Fenster auf dem Bildschirm geöffnet ..."
    python3 "$GUI_FILE" "$in" "$out" < /dev/null
    rc=$?
    if { [ "$rc" -eq 0 ] || [ "$rc" -eq 4 ]; } && [ -s "$out" ]; then
        if [ "$rc" -eq 4 ]; then
            # Bildrand auf 0: danach neu starten und die Einstellung einmalig wieder öffnen
            RAND_ONCE=1
            REBOOT_CHOICE="$(read_setting "$out" ZERO_REBOOT later)"
        fi
        S_DIM="$(read_setting "$out" DIM_ENABLED "$S_DIM")"
        S_TIMEOUT="$(read_setting "$out" DIM_TIMEOUT "$S_TIMEOUT")"
        S_MAX="$(read_setting "$out" MAX_BRIGHTNESS "$S_MAX")"
        S_DIMB="$(read_setting "$out" DIM_BRIGHTNESS "$S_DIMB")"
        S_DESKTOP="$(read_setting "$out" DESKTOP_WAKE "$S_DESKTOP")"
        S_ROT="$(read_setting "$out" ROTATION "$S_ROT")"
        S_OS="$(read_setting "$out" OVERSCAN "$S_OS")"
        S_OS_L="$(read_setting "$out" OVERSCAN_LEFT "$S_OS_L")"
        S_OS_R="$(read_setting "$out" OVERSCAN_RIGHT "$S_OS_R")"
        S_OS_T="$(read_setting "$out" OVERSCAN_TOP "$S_OS_T")"
        S_OS_B="$(read_setting "$out" OVERSCAN_BOTTOM "$S_OS_B")"
        return 0
    fi
    [ "$rc" -eq 1 ] && return 1
    echo "Grafische Einstellungen nicht möglich - weiter im Textmenü."
    return 2
}

# Nach dem nächsten Start die grafische Einstellung einmalig öffnen (Autostart des Benutzers)
setup_rand_once() {
    local user home auto
    user="${SUDO_USER:-$(id -un)}"
    home="$(getent passwd "$user" | cut -d: -f6)"
    [ -n "$home" ] && [ -d "$home" ] && [ -x "${INSTALL_DIR}/display_konfigurieren.sh" ] || return 1
    auto="${home}/.config/autostart/touch-display-rand-once.desktop"
    mkdir -p "$(dirname "$auto")" || return 1
    {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=Display-Bildrand einstellen (einmalig)"
        echo "Exec=${INSTALL_DIR}/display_konfigurieren.sh --once"
        echo "Terminal=false"
        echo "NoDisplay=true"
    } > "$auto"
    [ "$(id -un)" = "$user" ] || chown "${user}:" "$auto" "$(dirname "$auto")"
    return 0
}

custom_settings() {
    local rc
    custom_gui
    rc=$?
    [ "$rc" -eq 2 ] && { custom_menu; return $?; }
    return "$rc"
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
    local conf="${WORK}/settings.conf" rc ROOT_MODE="--install"
    [ "$OFFLINE" -eq 1 ] && ROOT_MODE="--apply"
    {
        echo "DIM_ENABLED=${S_DIM}"
        echo "DIM_TIMEOUT=${S_TIMEOUT}"
        echo "MAX_BRIGHTNESS=${S_MAX}"
        echo "DIM_BRIGHTNESS=${S_DIMB}"
        echo "DESKTOP_WAKE=${S_DESKTOP}"
        echo "ROTATION=${S_ROT}"
        echo "OVERSCAN=${S_OS}"
        echo "OVERSCAN_LEFT=${S_OS_L}"
        echo "OVERSCAN_RIGHT=${S_OS_R}"
        echo "OVERSCAN_TOP=${S_OS_T}"
        echo "OVERSCAN_BOTTOM=${S_OS_B}"
    } > "$conf"
    chmod 644 "$conf"
    if [ "$UI" = "dialog" ]; then
        # Ausgabe in einem Fenster mit OK-Knopf (antippbar)
        term_size
        { "${AS_ROOT[@]}" bash "$SELF_FILE" "$ROOT_MODE" "$conf" "$WORK" < /dev/null; echo "$?" > "${WORK}/.rc"; } 2>&1 \
            | dialog --input-fd 3 --title "Installation" --ok-label "OK" \
                --programbox "$(( TERM_ROWS - 2 ))" "$(( TERM_COLS - 4 ))" 3< /dev/tty 2>/dev/null
        rc="$(cat "${WORK}/.rc" 2>/dev/null || echo 1)"
    else
        [ "$UI" = "whiptail" ] && clear
        "${AS_ROOT[@]}" bash "$SELF_FILE" "$ROOT_MODE" "$conf" "$WORK" < /dev/null
        rc=$?
        echo ""
    fi
    if [ "$rc" -ne 0 ]; then
        ui_message "Die Installation ist mit einem Fehler abgebrochen.\nBitte die Meldungen prüfen und erneut versuchen."
        [ "$UI" = "dialog" ] && clear
        echo "Installation fehlgeschlagen (Code $rc)."
        return "$rc"
    fi
    if [ "${RAND_ONCE:-0}" = "1" ]; then
        if setup_rand_once; then
            echo "Nach dem Neustart öffnet sich die Bildrand-Einstellung einmalig."
        else
            echo "WARNUNG: Einstellung nach dem Neustart konnte nicht vorbereitet werden."
        fi
        if [ "$REBOOT_CHOICE" = "now" ]; then
            [ "$UI" = "dialog" ] && clear
            echo "Starte neu..."
            "${AS_ROOT[@]}" reboot
        else
            ui_message "Bildrand auf 0 gesetzt.\n\nBitte den Pi später neu starten.\nDanach öffnet sich die Bildrand-Einstellung einmalig."
            [ "$UI" = "dialog" ] && clear
            echo "Bitte später neu starten: sudo reboot"
        fi
        return 0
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

# ---------- Nach dem Neustart: gleich die grafische Einstellung ----------
if [ "$MODE" = "--rand" ]; then
    if [ "$HAS_SAVED" -eq 1 ]; then load_saved; else load_defaults; fi
    custom_settings && { run_install; exit $?; }
    [ "$UI" = "dialog" ] && clear
    echo "Beendet, nichts geändert."
    exit 0
fi

# ---------- Hauptmenü ----------
while true; do
    if [ "$HAS_SAVED" -eq 1 ]; then
        load_saved
        CHOICE="$(ui_menu "System: ${PRETTY_NAME}\nInstalliert, aktuelle Einstellungen:\n$(summary)" "Beenden" \
            "1" "Update - gespeicherte Einstellungen behalten" \
            "2" "Schnellinstallation - Standardwerte (60 s, ${DEF_MAX} % / ${DEF_DIMB} %, 0°)" \
            "3" "Benutzerdefiniert - Einstellungen anpassen" \
            "0" "Beenden")"
        case "$CHOICE" in
            1) run_install; exit $? ;;
            2) load_defaults; run_install; exit $? ;;
            3) custom_settings && { run_install; exit $?; } ;;
            *) clear; echo "Beendet, nichts geändert."; exit 0 ;;
        esac
    else
        load_defaults
        CHOICE="$(ui_menu "System: ${PRETTY_NAME}\n\nWie soll installiert werden?" "Beenden" \
            "1" "Schnellinstallation - Standardwerte (60 s, ${DEF_MAX} % / ${DEF_DIMB} %, 0°)" \
            "2" "Benutzerdefiniert - Einstellungen anpassen" \
            "0" "Beenden")"
        case "$CHOICE" in
            1) run_install; exit $? ;;
            2) custom_settings && { run_install; exit $?; } ;;
            *) clear; echo "Beendet, nichts geändert."; exit 0 ;;
        esac
    fi
done
fi

# ============================================================
# INSTALLATION (mit Root-Rechten)
# ============================================================
set -e
APPLY_ONLY=0
[ "$MODE" = "--apply" ] && APPLY_ONLY=1
SETTINGS_IN="${2:-}"
STATUS_DIR="${3:-}"
if [ -n "$STATUS_DIR" ] && [ -s "${STATUS_DIR}/repo_version" ]; then
    INSTALLER_VERSION="$(cat "${STATUS_DIR}/repo_version")"
fi

if [ "$EUID" -ne 0 ]; then
    echo "FEHLER: Die Installation braucht Root-Rechte."
    exit 1
fi

NEW_DIM="$(read_setting "$SETTINGS_IN" DIM_ENABLED "$DEF_DIM")"
NEW_TIMEOUT="$(read_setting "$SETTINGS_IN" DIM_TIMEOUT "$DEF_TIMEOUT")"
NEW_MAX="$(read_setting "$SETTINGS_IN" MAX_BRIGHTNESS "$DEF_MAX")"
NEW_DIMB="$(read_setting "$SETTINGS_IN" DIM_BRIGHTNESS "$DEF_DIMB")"
NEW_DESKTOP="$(read_setting "$SETTINGS_IN" DESKTOP_WAKE "$DEF_DESKTOP")"
NEW_ROT="$(read_setting "$SETTINGS_IN" ROTATION "$DEF_ROT")"
NEW_OS="$(read_setting "$SETTINGS_IN" OVERSCAN "$DEF_OS")"
NEW_OS_L="$(read_setting "$SETTINGS_IN" OVERSCAN_LEFT "$DEF_OS_L")"
NEW_OS_R="$(read_setting "$SETTINGS_IN" OVERSCAN_RIGHT "$DEF_OS_R")"
NEW_OS_T="$(read_setting "$SETTINGS_IN" OVERSCAN_TOP "$DEF_OS_T")"
NEW_OS_B="$(read_setting "$SETTINGS_IN" OVERSCAN_BOTTOM "$DEF_OS_B")"
[[ "$NEW_ROT" =~ ^[0-3]$ ]] || NEW_ROT=0
for v in NEW_OS_L NEW_OS_R NEW_OS_T NEW_OS_B; do
    [[ "${!v}" =~ ^[0-9]+$ ]] || printf -v "$v" '%s' 0
done
OLD_ROT="$(read_setting "$SETTINGS_FILE" ROTATION 0)"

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

# Erstinstallation: Bildrand immer 0 - nach dem Neustart öffnet sich einmalig "Display Konfigurieren",
# dort wird der Rand dann passend zum Bildschirm eingestellt (nicht bei Updates)
if [ "$FIRST_INSTALL" -eq 1 ]; then
    NEW_OS=0; NEW_OS_L=0; NEW_OS_R=0; NEW_OS_T=0; NEW_OS_B=0
fi

echo "System:      ${PRETTY_NAME}"
echo "Codename:    ${CODENAME} (${ARCH})"
echo "Config:      ${CONFIG}"
if [ "$APPLY_ONLY" -eq 1 ]; then
    echo "Modus:       Nur Einstellungen übernehmen (ohne Internet)"
elif [ "$FIRST_INSTALL" -eq 1 ]; then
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
echo "Ausrichtung: $(( NEW_ROT * 90 ))°"
if [ "$NEW_OS" = "1" ]; then
    echo "Bildrand:    links ${NEW_OS_L}, rechts ${NEW_OS_R}, oben ${NEW_OS_T}, unten ${NEW_OS_B} px"
else
    echo "Bildrand:    aus"
fi
echo ""

if [ "$APPLY_ONLY" -eq 1 ]; then
# ============================================================
# Nur Einstellungen übernehmen: Dateien der letzten Installation, kein apt, kein Download
# ============================================================
info "[1-3/6] Nutze die installierten Dateien (${FILES_DIR}) ..."
if [ "$FIRST_INSTALL" -eq 1 ] || [ ! -f "${FILES_DIR}/config.txt" ]; then
    echo "FEHLER: Treiber ist nicht vollständig installiert. Bitte einmal über den Updater installieren."
    exit 1
fi
for f in config.txt touch_driver.py touch.service desktop_wake.py rotate_screen.sh \
         display_settings.py display_konfigurieren.sh display_konfigurieren.png; do
    if [ -f "${FILES_DIR}/${f}" ]; then
        cp "${FILES_DIR}/${f}" "${TMP_DIR}/${f}"
    elif [ -f "${INSTALL_DIR}/${f}" ]; then
        cp "${INSTALL_DIR}/${f}" "${TMP_DIR}/${f}"
    elif [ "$f" = "touch.service" ] && [ -f "$SERVICE_FILE" ]; then
        cp "$SERVICE_FILE" "${TMP_DIR}/${f}"
    fi
done
for f in config.txt touch_driver.py touch.service desktop_wake.py rotate_screen.sh display_settings.py \
         display_konfigurieren.sh; do
    [ -f "${TMP_DIR}/${f}" ] || { echo "FEHLER: ${f} fehlt. Bitte einmal über den Updater installieren."; exit 1; }
done
else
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
# Einstellungsfenster "Display Konfigurieren"
apt-get install -y python3-tk >/dev/null 2>&1 || warn "python3-tk nicht installierbar (Einstellungsfenster ohne Funktion)."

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
    # Drehen des Bildes im Desktop (Wayland: wlr-randr, X11: xrandr)
    apt-get install -y wlr-randr >/dev/null 2>&1 || warn "wlr-randr nicht installierbar (nur für Wayland-Desktop nötig)."
    apt-get install -y x11-xserver-utils >/dev/null 2>&1 || warn "xrandr nicht installierbar (nur für X11-Desktop nötig)."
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
for f in config.txt touch_driver.py touch.service desktop_wake.py rotate_screen.sh \
         display_settings.py display_konfigurieren.sh; do
    curl -fsSL "${RAW}/${f}?nocache=$(date +%s%N)" -o "${TMP_DIR}/${f}"
    sed -i 's/\r$//' "${TMP_DIR}/${f}"
done
curl -fsSL "${RAW}/display_konfigurieren.png?nocache=$(date +%s%N)" -o "${TMP_DIR}/display_konfigurieren.png" \
    || warn "Symbol für die Verknüpfung nicht geladen."


# Kopie für das Übernehmen ohne Internet (Verknüpfung "Display Konfigurieren")
mkdir -p "$FILES_DIR"
for f in config.txt touch_driver.py touch.service desktop_wake.py rotate_screen.sh \
         display_settings.py display_konfigurieren.sh display_konfigurieren.png; do
    if [ -f "${TMP_DIR}/${f}" ]; then cp "${TMP_DIR}/${f}" "${FILES_DIR}/${f}"; fi
done
chmod -R a+rX "$FILES_DIR"
fi

# ============================================================
# 4. config.txt zusammenführen
# ============================================================
# Die Display-Einstellungen stehen in einem markierten Block. Bei einem Update wird
# nur dieser Block erneuert. Alles außerhalb (z. B. disable_splash=1 vom Bootscreen
# oder eigene Ergänzungen) bleibt erhalten.
info "[4/6] Aktualisiere ${CONFIG} ..."
python3 - "$CONFIG" "${TMP_DIR}/config.txt" "$NEW_BOOT" "${TMP_DIR}/config.new" \
    "$NEW_ROT" "$NEW_OS" "$NEW_OS_L" "$NEW_OS_R" "$NEW_OS_T" "$NEW_OS_B" << 'PYEOF'
import sys

cfg_path, tpl_path, new_boot, out_path = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4]
rot, use_os = int(sys.argv[5]), sys.argv[6] == "1"
os_l, os_r, os_t, os_b = sys.argv[7:11]
# Diese Einträge verwaltet der Installer selbst (Bildrand, Ausrichtung)
MANAGED = ("disable_overscan=", "overscan_left=", "overscan_right=", "overscan_top=",
           "overscan_bottom=", "display_rotate=", "display_lcd_rotate=")
BEGIN = "# >>> display_hat_rpi - automatisch verwaltet, bitte nicht von Hand ändern >>>"
END = "# <<< display_hat_rpi <<<"
# Einstellungen, die bei einer Erstinstallation aus der alten config.txt übernommen werden
KEEP_ON_FIRST_INSTALL = ("disable_splash=", "dtparam=eee=")
FKMS = "dtoverlay=vc4-fkms-v3d"

try:
    with open(cfg_path) as f:
        old = f.read().splitlines()
except FileNotFoundError:
    old = []
with open(tpl_path) as f:
    tpl = [l.rstrip() for l in f.read().splitlines()]
tpl_original = list(tpl)

def managed(line):
    return line.strip().startswith(MANAGED)

# Bildrand an der Stelle der bisherigen Overscan-Zeilen einsetzen
pos = next((i for i, l in enumerate(tpl) if managed(l)), None)
tpl = [l for l in tpl if not managed(l)]
if new_boot:
    # Bookworm/Trixie (fkms): die Firmware-Overscan-Werte wirken dort nicht auf den Desktop.
    # Der Bildrand steht in cmdline.txt (video=...,margin_*), siehe Installer.
    os_lines = ["# Bildrand: auf Bookworm/Trixie in cmdline.txt (video=...,margin_...)",
                "disable_overscan=1"]
elif use_os:
    os_lines = ["disable_overscan=0", "overscan_left=" + os_l, "overscan_right=" + os_r,
                "overscan_top=" + os_t, "overscan_bottom=" + os_b]
else:
    os_lines = ["disable_overscan=1"]
if pos is None:
    pos = len(tpl)
tpl[pos:pos] = os_lines

# Ausrichtung: auf Buster/Bullseye dreht die Firmware das Bild,
# auf Bookworm/Trixie (fkms) übernimmt das der Desktop (rotate_screen.sh)
if not new_boot and rot:
    if rot in (1, 3):
        swap = {"framebuffer_width": "framebuffer_height", "framebuffer_height": "framebuffer_width"}
        values = {l.split("=", 1)[0].strip(): l.split("=", 1)[1].strip()
                  for l in tpl if l.strip().split("=", 1)[0] in swap and "=" in l}
        tpl = [swap[l.split("=", 1)[0].strip()] + "=" + values[l.split("=", 1)[0].strip()]
               if "=" in l and l.split("=", 1)[0].strip() in swap and len(values) == 2 else l for l in tpl]
    tpl.append("display_rotate=%d" % rot)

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
    for l in before + after:
        if is_setting(l) and managed(l):
            print("    Entfernt (wird jetzt vom Installer verwaltet): " + l.strip())
    before = [l for l in before if not managed(l)]
    after = [l for l in after if not managed(l)]
    kept = [l for l in before + after if is_setting(l)]
elif any(l.strip().startswith("dpi_output_format=") for l in old):
    # Altinstallation ohne Markierung: alles übernehmen, was nicht aus der Vorlage stammt
    mode = "migration"
    known = {l.strip() for l in tpl + tpl_original} | {FKMS, "#" + FKMS}
    kept = [l for l in old if is_setting(l) and l.strip() not in known and not managed(l)]
    before = []
    after = ([""] + ["# Zusätzliche Einstellungen (beim Update übernommen)"] + kept) if kept else []
else:
    # Erstinstallation: Vorlage ersetzt die Standard-config, bekannte Fremd-Einstellungen bleiben
    mode = "neu"
    kept = [l for l in old if is_setting(l) and l.strip().startswith(KEEP_ON_FIRST_INSTALL)]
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

# Bookworm/Trixie: Bildrand über den Grafiktreiber (fkms "margins") in cmdline.txt.
# overscan_* in der config.txt liest dort zwar die Firmware, der Desktop ignoriert es aber.
CMDLINE="$(dirname "$CONFIG")/cmdline.txt"
if [ "$NEW_BOOT" -eq 1 ] && [ -f "$CMDLINE" ]; then
    # Anschluss des Displays (fkms meldet das DPI-Display als DSI-1)
    DRM_CONN="DSI-1"
    for c in /sys/class/drm/card*-DSI-* /sys/class/drm/card*-DPI-*; do
        [ -e "$c" ] || continue
        DRM_CONN="${c##*/card[0-9]-}"
        break
    done
    python3 - "$CMDLINE" "${TMP_DIR}/cmdline.new" "$DRM_CONN" "${TMP_DIR}/config.new" \
        "$NEW_OS" "$NEW_OS_L" "$NEW_OS_R" "$NEW_OS_T" "$NEW_OS_B" << 'PYEOF'
import re, sys
src, out, conn, cfg = sys.argv[1:5]
use_os = sys.argv[5] == "1"
l, r, t, b = [int(x) for x in sys.argv[6:10]]
w, h = 800, 480
for line in open(cfg):
    m = re.match(r"\s*hdmi_timings\s*=\s*(\d+)\s+\d+\s+\d+\s+\d+\s+\d+\s+(\d+)", line)
    if m:
        w, h = int(m.group(1)), int(m.group(2))
tokens = open(src).read().split()
# eigene/alte Bildrand-Einträge entfernen (video=<Anschluss>:... bzw. DSI/DPI mit margin_)
tokens = [x for x in tokens if not (x.startswith("video=" + conn + ":")
          or (re.match(r"video=(DSI|DPI)-\d+:", x) and "margin_" in x))]
if use_os and (l or r or t or b):
    if l + r >= w or t + b >= h:
        print("    WARNUNG: Bildrand zu groß, wird nicht gesetzt.")
    else:
        tokens.append("video=%s:%dx%d,margin_left=%d,margin_right=%d,margin_top=%d,margin_bottom=%d"
                      % (conn, w, h, l, r, t, b))
with open(out, "w") as f:
    f.write(" ".join(tokens) + "\n")
PYEOF
    if ! cmp -s "$CMDLINE" "${TMP_DIR}/cmdline.new"; then
        BACKUP="${CMDLINE}.backup-$(date +%Y%m%d-%H%M%S)"
        cp "$CMDLINE" "$BACKUP"
        cp "${TMP_DIR}/cmdline.new" "$CMDLINE"
        CONFIG_CHANGED=1
        echo "    Bildrand in ${CMDLINE} gesetzt (Anschluss ${DRM_CONN}). Backup: ${BACKUP}"
    fi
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
    echo "ROTATION=${NEW_ROT}"
    echo "OVERSCAN=${NEW_OS}"
    echo "OVERSCAN_LEFT=${NEW_OS_L}"
    echo "OVERSCAN_RIGHT=${NEW_OS_R}"
    echo "OVERSCAN_TOP=${NEW_OS_T}"
    echo "OVERSCAN_BOTTOM=${NEW_OS_B}"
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

# Bild im Desktop drehen (Bookworm/Trixie mit fkms)
ROT_CHANGED=0
[ "$OLD_ROT" = "$NEW_ROT" ] || ROT_CHANGED=1
ROTATE_AUTOSTART="/etc/xdg/autostart/touch-rotate.desktop"
if [ "$NEW_BOOT" -eq 1 ]; then
    cp "${TMP_DIR}/rotate_screen.sh" "${INSTALL_DIR}/rotate_screen.sh"
    chmod 755 "${INSTALL_DIR}/rotate_screen.sh"
    {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=Touch Bildschirm-Ausrichtung"
        echo "Comment=Dreht das Bild gemäß /etc/touch-driver.conf"
        echo "Exec=${INSTALL_DIR}/rotate_screen.sh"
        echo "NoDisplay=true"
    } > "$ROTATE_AUTOSTART"
    chmod 644 "$ROTATE_AUTOSTART"
    if [ -f "$LABWC_AUTOSTART" ] && ! grep -q "xdg-autostart\|rotate_screen" "$LABWC_AUTOSTART"; then
        echo "${INSTALL_DIR}/rotate_screen.sh &" >> "$LABWC_AUTOSTART"
    fi
fi

# Einstellungsfenster und Desktop-Verknüpfung "Display Konfigurieren"
# (install.sh selbst wird mit abgelegt: die Verknüpfung startet "install.sh --gui")
put_file() {   # put_file QUELLE ZIEL MODUS  (neue Datei + mv, falls das Ziel gerade läuft)
    cp "$1" "${2}.new" && chmod "$3" "${2}.new" && mv -f "${2}.new" "$2"
}
[ "$APPLY_ONLY" -eq 1 ] || put_file "$0" "${INSTALL_DIR}/install.sh" 755
put_file "${TMP_DIR}/display_settings.py" "${INSTALL_DIR}/display_settings.py" 755
put_file "${TMP_DIR}/display_konfigurieren.sh" "${INSTALL_DIR}/display_konfigurieren.sh" 755
[ -s "${TMP_DIR}/display_konfigurieren.png" ] && \
    put_file "${TMP_DIR}/display_konfigurieren.png" "${INSTALL_DIR}/display_konfigurieren.png" 644

DESK_USER="${SUDO_USER:-}"
if [ -z "$DESK_USER" ] || [ "$DESK_USER" = "root" ]; then
    DESK_USER="$(getent passwd 1000 | cut -d: -f1)"
fi
DESK_HOME="$(getent passwd "$DESK_USER" | cut -d: -f6 || true)"
DESK_DIR=""
if [ -n "$DESK_USER" ] && [ -d "$DESK_HOME" ]; then
    DESK_DIR="$(runuser -u "$DESK_USER" -- xdg-user-dir DESKTOP 2>/dev/null || true)"
    if [ -z "$DESK_DIR" ] || [ "$DESK_DIR" = "$DESK_HOME" ]; then
        DESK_DIR="${DESK_HOME}/Desktop"
    fi
fi
if [ -n "$DESK_DIR" ] && [ -d "$DESK_DIR" ]; then
    LAUNCHER="${DESK_DIR}/display-konfigurieren.desktop"
    {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=Display Konfigurieren"
        echo "Comment=Bildrand, Dimmen und Ausrichtung des Displays einstellen"
        echo "Exec=${INSTALL_DIR}/display_konfigurieren.sh"
        echo "Icon=${INSTALL_DIR}/display_konfigurieren.png"
        echo "Terminal=false"
        echo "Categories=Settings;"
    } > "$LAUNCHER"
    chmod 755 "$LAUNCHER"
    chown "${DESK_USER}:" "$LAUNCHER"
    # Doppelklick ohne Rückfrage "Ausführen?" (Dateimanager des Desktops)
    LIBFM_CONF="${DESK_HOME}/.config/libfm/libfm.conf"
    if [ ! -f "$LIBFM_CONF" ]; then
        runuser -u "$DESK_USER" -- mkdir -p "$(dirname "$LIBFM_CONF")"
        printf '[config]\nquick_exec=1\n' > "$LIBFM_CONF"
        chown "${DESK_USER}:" "$LIBFM_CONF"
    elif grep -q "^quick_exec=" "$LIBFM_CONF"; then
        sed -i 's/^quick_exec=.*/quick_exec=1/' "$LIBFM_CONF"
    elif grep -q "^\[config\]" "$LIBFM_CONF"; then
        sed -i '/^\[config\]/a quick_exec=1' "$LIBFM_CONF"
    else
        printf '\n[config]\nquick_exec=1\n' >> "$LIBFM_CONF"
    fi
    echo "    Verknüpfung \"Display Konfigurieren\" auf dem Desktop: ${LAUNCHER}"
else
    echo "    Kein Desktop-Ordner gefunden - keine Verknüpfung angelegt."
fi

# Erstinstallation: nach dem Neustart einmalig "Display Konfigurieren" öffnen
# (der Eintrag löscht sich beim Start selbst, siehe display_konfigurieren.sh --once)
if [ "$FIRST_INSTALL" -eq 1 ] && [ -n "$DESK_USER" ] && [ -d "$DESK_HOME" ]; then
    ONCE_AUTO="${DESK_HOME}/.config/autostart/touch-display-rand-once.desktop"
    runuser -u "$DESK_USER" -- mkdir -p "$(dirname "$ONCE_AUTO")"
    {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=Display-Bildrand einstellen (einmalig)"
        echo "Exec=${INSTALL_DIR}/display_konfigurieren.sh --once"
        echo "Terminal=false"
        echo "NoDisplay=true"
    } > "$ONCE_AUTO"
    chown "${DESK_USER}:" "$ONCE_AUTO"
    echo "    Bildrand ist 0. Nach dem Neustart öffnet sich einmalig \"Display Konfigurieren\" zum Einstellen."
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
# (nur bei einer echten Installation - das Übernehmen ändert die Version nicht)
[ "$APPLY_ONLY" -eq 1 ] || write_version_marker "$INSTALLER_VERSION"

echo "=== Fertig! ==="

# Neustart nur, wenn er wirklich nötig ist (das Menü fragt danach)
if [ "$FIRST_INSTALL" -eq 1 ] || [ "$CONFIG_CHANGED" -eq 1 ] || [ "$HELPER_NEW" -eq 1 ] || [ "$ROT_CHANGED" -eq 1 ]; then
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

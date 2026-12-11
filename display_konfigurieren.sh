#!/bin/bash
# Öffnet die Display-Einstellungen (Bildrand, Dimmen, Drehen) in einem Terminal.
# Wird von der Desktop-Verknüpfung "Display Konfigurieren" gestartet und einmalig
# nach "Bildrand auf 0 setzen" über den Autostart (--once).
DIR="/opt/touch-driver"

if [ "${1:-}" = "--once" ]; then
    rm -f "$HOME/.config/autostart/touch-display-rand-once.desktop"
    sleep 6    # Desktop fertig starten lassen
fi

# Schon in einem Terminal: direkt starten
if [ -t 0 ] && [ -t 1 ]; then
    exec bash "$DIR/install.sh" --gui
fi

if command -v lxterminal >/dev/null 2>&1; then
    exec lxterminal --title="Display Konfigurieren" -e "bash $DIR/install.sh --gui"
elif command -v x-terminal-emulator >/dev/null 2>&1; then
    exec x-terminal-emulator -e bash "$DIR/install.sh" --gui
fi
echo "Kein Terminal gefunden. Bitte im Terminal starten: bash $DIR/install.sh --gui" >&2
exit 1

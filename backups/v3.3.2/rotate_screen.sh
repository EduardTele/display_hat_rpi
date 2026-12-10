#!/bin/bash
# Dreht das Bild im Desktop gemäß ROTATION in /etc/touch-driver.conf
# (Bookworm/Trixie; unter Buster dreht die Firmware über display_rotate in config.txt)
# ROTATION: 0 = 0°, 1 = 90°, 2 = 180°, 3 = 270° (im Uhrzeigersinn)

ROT="$(sed -n 's/^ROTATION=\([0-3]\).*/\1/p' /etc/touch-driver.conf 2>/dev/null | tail -n 1)"
ROT="${ROT:-0}"

# Desktop fertig starten lassen
sleep 2

if [ -n "$WAYLAND_DISPLAY" ] && command -v wlr-randr >/dev/null 2>&1; then
    case "$ROT" in 1) T=90 ;; 2) T=180 ;; 3) T=270 ;; *) T=normal ;; esac
    OUTPUTS="$(wlr-randr 2>/dev/null | awk '/^[^ \t]/ {print $1}')"
    OUT="$(echo "$OUTPUTS" | grep -m 1 '^DPI')"
    [ -z "$OUT" ] && OUT="$(echo "$OUTPUTS" | head -n 1)"
    [ -n "$OUT" ] && wlr-randr --output "$OUT" --transform "$T"
elif [ -n "$DISPLAY" ] && command -v xrandr >/dev/null 2>&1; then
    case "$ROT" in 1) T=right ;; 2) T=inverted ;; 3) T=left ;; *) T=normal ;; esac
    OUTPUTS="$(xrandr 2>/dev/null | awk '/ connected/ {print $1}')"
    OUT="$(echo "$OUTPUTS" | grep -m 1 '^DPI')"
    [ -z "$OUT" ] && OUT="$(echo "$OUTPUTS" | head -n 1)"
    [ -n "$OUT" ] && xrandr --output "$OUT" --rotate "$T"
fi
exit 0

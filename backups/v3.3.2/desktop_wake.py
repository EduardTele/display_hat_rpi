#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Desktop-Aktivität an den Touch-Treiber melden.

Läuft im Desktop des angemeldeten Benutzers (Autostart) und meldet jede Eingabe,
die der Desktop sieht - auch Maus und Tastatur über VNC und in jedem Programm.
Der Touch-Treiber hellt daraufhin die Hintergrundbeleuchtung auf.

  X11 (Buster, oder X11-Sitzung):        Leerlaufzeit über xprintidle
  Wayland (Bookworm/Trixie, Standard):   Aktiv/Leerlauf über swayidle

Abschaltbar über DESKTOP_WAKE=0 in /etc/touch-driver.conf (wirkt ohne Neustart).
"""
import os
import sys
import time
import fcntl
import select
import shutil
import subprocess

SETTINGS_FILE = "/etc/touch-driver.conf"
ACTIVITY_DIR = "/run/touch-driver"
ACTIVITY_FILE = ACTIVITY_DIR + "/desktop-activity"
SIGNAL_INTERVAL = 1.0      # höchstens einmal pro Sekunde melden
IDLE_LIMIT_MS = 1500       # X11: als aktiv gilt, wer in den letzten 1,5 s etwas getan hat

_enabled_cache = (0.0, True)


def log(msg):
    print("desktop_wake: " + msg, flush=True)


def enabled():
    """DESKTOP_WAKE aus der Einstellungsdatei, höchstens alle 5 s neu gelesen."""
    global _enabled_cache
    checked, value = _enabled_cache
    if time.time() - checked < 5:
        return value
    value = True
    try:
        with open(SETTINGS_FILE) as f:
            for line in f:
                line = line.strip()
                if line.startswith("DESKTOP_WAKE="):
                    value = line.split("=", 1)[1].strip().strip('"') != "0"
    except OSError:
        pass
    _enabled_cache = (time.time(), value)
    return value


def signal_activity():
    try:
        os.utime(ACTIVITY_FILE, None)
    except FileNotFoundError:
        try:
            with open(ACTIVITY_FILE, "a"):
                pass
        except OSError:
            pass
    except OSError:
        pass


def run_x11():
    if not shutil.which("xprintidle"):
        log("xprintidle fehlt - X11-Überwachung nicht möglich")
        return False
    log("Überwache X11-Desktop")
    last = 0.0
    errors = 0
    while True:
        if enabled():
            try:
                idle = int(subprocess.check_output(["xprintidle"], timeout=5).strip())
                errors = 0
                if idle < IDLE_LIMIT_MS and time.time() - last >= SIGNAL_INTERVAL:
                    signal_activity()
                    last = time.time()
            except Exception:
                errors += 1
                if errors > 30:          # Desktop beendet
                    log("X11 nicht mehr erreichbar - beende")
                    return True
        time.sleep(1)


def run_wayland():
    if not shutil.which("swayidle"):
        log("swayidle fehlt - Wayland-Überwachung nicht möglich")
        return False
    log("Überwache Wayland-Desktop")
    proc = subprocess.Popen(
        ["swayidle", "-w", "timeout", "1", "echo idle", "resume", "echo active"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True, bufsize=1)
    state = "active"                     # direkt nach der Anmeldung ist jemand da
    last = 0.0
    while True:
        ready, _, _ = select.select([proc.stdout], [], [], 1.0)
        if ready:
            line = proc.stdout.readline()
            if not line:
                break                    # swayidle beendet (Desktop beendet)
            line = line.strip()
            if line in ("idle", "active"):
                state = line
        if state == "active" and enabled() and time.time() - last >= SIGNAL_INTERVAL:
            signal_activity()
            last = time.time()
        if proc.poll() is not None:
            break
    log("swayidle beendet - beende")
    return True


def main():
    lock = open("/tmp/desktop_wake_%d.lock" % os.getuid(), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return                           # läuft bereits
    time.sleep(3)                        # Desktop fertig starten lassen
    if os.environ.get("WAYLAND_DISPLAY") and run_wayland():
        return
    if os.environ.get("DISPLAY") and run_x11():
        return
    log("Kein unterstützter Desktop gefunden - nichts zu tun")


if __name__ == "__main__":
    main()

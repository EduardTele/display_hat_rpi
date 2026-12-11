import os
import stat
import sys
import time
import select
import fcntl
import threading
from smbus2 import SMBus, i2c_msg
from evdev import UInput, ecodes as e, AbsInfo, list_devices, InputDevice
import RPi.GPIO as GPIO
from rpi_hardware_pwm import HardwarePWM

# --- SINGLETON INSTANCE LOCK (Verhindert Doppelstart) ---
LOCK_FILE = "/tmp/touch_driver.lock"
lock_fd = open(LOCK_FILE, "w")
try:
    fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except IOError:
    print("FEHLER: touch_driver.py läuft bereits in einer anderen Instanz! Beende dieses Skript.")
    sys.exit(0)

DRIVER_VERSION = "1.6.0"

# --- KONFIGURATION ---
BASE_WIDTH, BASE_HEIGHT = 800, 480 
SENSOR_MAX_X, SENSOR_MAX_Y = 1792.0, 1024.0 

WAKE_PIN = 19
RESET_PIN = 26
BACKLIGHT_PIN = 18 

# Standardwerte - werden von /etc/touch-driver.conf überschrieben (Einstellung beim Installieren)
DIM_ENABLED = True      # Automatisch dimmen
DIM_TIMEOUT = 60.0      # Zeit in Sekunden bis zum Abdunkeln
DESKTOP_WAKE = True     # Auch bei Aktivität im Desktop (z. B. über VNC) aufhellen
ROTATION = None         # 0-3 aus der Einstellungsdatei (None = aus config.txt lesen)
DIM_BRIGHTNESS = 0.32   # Gedimmte Helligkeit (32%)
MAX_BRIGHTNESS = 0.76   # Volle Helligkeit (76%)

# --- AUFWACHEN DURCH ANDERE EINGABEGERÄTE ---
# Geräte, deren Name einen dieser Texte enthält, wecken die Anzeige NICHT auf.
# "Universal-Touch-Pro" ist die eigene virtuelle Touch-Eingabe dieses Treibers.
IGNORE_DEVICE_NAMES = ["Universal-Touch-Pro"]
# Reine Wecker-Geräte: jedes Ereignis von ihnen weckt die Anzeige auf, auch ein
# neutrales EV_MSC. Gilt für die hier genannten Namen und automatisch für jedes Gerät,
# das weder Tasten noch Maus- oder Achsenbewegungen senden kann (z. B. das virtuelle
# Gerät "Pruefsoftware-Display-Wecker" der Prüfsoftware).
WAKE_DEVICE_NAMES = ["Pruefsoftware-Display-Wecker"]
# Analoge Achsen (Joystick, Gamepad-Trigger) zählen erst ab dieser Auslenkung
# als Eingabe (Anteil des Wertebereichs), damit Rauschen nicht aufweckt.
AXIS_THRESHOLD = 0.15

SETTINGS_FILE = "/etc/touch-driver.conf"
# Das Desktop-Hilfsprogramm (desktop_wake.py) aktualisiert diese Datei bei Aktivität
ACTIVITY_DIR = "/run/touch-driver"
ACTIVITY_FILE = ACTIVITY_DIR + "/desktop-activity"
# Live-Vorschau der Helligkeit (display_settings.py aus dem Installer schreibt den Wert in Prozent;
# gilt nur, solange die Datei höchstens PREVIEW_MAX_AGE Sekunden alt ist)
PREVIEW_FILE = ACTIVITY_DIR + "/brightness-preview"
PREVIEW_READY_FILE = ACTIVITY_DIR + "/preview-ready"
PREVIEW_MAX_AGE = 3.0

system_state = {
    "last_activity": time.time(),
    "target_brightness": MAX_BRIGHTNESS,
    "preview": None
}

def log(msg):
    print(msg)
    sys.stdout.flush()

def load_settings():
    """Liest /etc/touch-driver.conf (KEY=WERT). Fehlende Werte behalten den Standard."""
    global DIM_ENABLED, DIM_TIMEOUT, DESKTOP_WAKE, MAX_BRIGHTNESS, DIM_BRIGHTNESS, ROTATION
    values = {}
    try:
        with open(SETTINGS_FILE) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    key, val = line.split("=", 1)
                    values[key.strip()] = val.strip().strip('"')
    except OSError:
        pass
    try:
        DIM_ENABLED = values.get("DIM_ENABLED", "1" if DIM_ENABLED else "0") != "0"
        DESKTOP_WAKE = values.get("DESKTOP_WAKE", "1" if DESKTOP_WAKE else "0") != "0"
        DIM_TIMEOUT = max(5.0, float(values.get("DIM_TIMEOUT", DIM_TIMEOUT)))
        # Helligkeiten stehen in Prozent in der Datei
        if "MAX_BRIGHTNESS" in values:
            MAX_BRIGHTNESS = min(1.0, max(0.05, float(values["MAX_BRIGHTNESS"]) / 100.0))
        if values.get("ROTATION", "") in ("0", "1", "2", "3"):
            ROTATION = int(values["ROTATION"])
        if "DIM_BRIGHTNESS" in values:
            DIM_BRIGHTNESS = min(MAX_BRIGHTNESS, max(0.0, float(values["DIM_BRIGHTNESS"]) / 100.0))
    except ValueError as err:
        log(f"Ungültiger Wert in {SETTINGS_FILE}: {err}")
    system_state["target_brightness"] = MAX_BRIGHTNESS
    log(f"Einstellungen: Dimmen={'an' if DIM_ENABLED else 'aus'}, nach {int(DIM_TIMEOUT)} s, "
        f"Helligkeit {round(MAX_BRIGHTNESS * 100)} % / gedimmt {round(DIM_BRIGHTNESS * 100)} %, "
        f"Desktop/VNC weckt auf={'ja' if DESKTOP_WAKE else 'nein'}")

def prepare_activity_file():
    """Ordner/Datei anlegen, die das Desktop-Hilfsprogramm (läuft als Benutzer) beschreiben darf."""
    try:
        os.makedirs(ACTIVITY_DIR, exist_ok=True)
        os.chmod(ACTIVITY_DIR, 0o1777)
        if not os.path.exists(ACTIVITY_FILE):
            open(ACTIVITY_FILE, "a").close()
        os.chmod(ACTIVITY_FILE, 0o666)
    except OSError as err:
        log(f"Aktivitätsdatei konnte nicht angelegt werden: {err}")

def read_brightness_preview():
    """Helligkeit aus der Vorschau-Datei (0.0-1.0) oder None, wenn keine aktuelle Vorschau da ist."""
    try:
        st = os.lstat(PREVIEW_FILE)
        if not stat.S_ISREG(st.st_mode) or time.time() - st.st_mtime > PREVIEW_MAX_AGE:
            return None
        fd = os.open(PREVIEW_FILE, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd) as f:
            value = float(f.read(16).strip())
    except (OSError, ValueError):
        return None
    if not 0.0 <= value <= 100.0:
        return None
    return value / 100.0

def brightness_preview_monitor():
    """Übernimmt die Live-Vorschau des Installers; danach wieder normale Helligkeit."""
    try:
        with open(PREVIEW_READY_FILE, "w") as f:
            f.write(str(os.getpid()))
        os.chmod(PREVIEW_READY_FILE, 0o644)
    except OSError as err:
        log(f"Vorschau nicht möglich: {err}")
        return
    while True:
        value = read_brightness_preview()
        if value is not None and system_state["preview"] is None:
            log("Helligkeits-Vorschau aktiv.")
        elif value is None and system_state["preview"] is not None:
            log("Helligkeits-Vorschau beendet.")
            wake()
        system_state["preview"] = value
        time.sleep(0.1)

def desktop_activity_monitor():
    """Prüft, ob das Desktop-Hilfsprogramm Aktivität gemeldet hat (Maus/Tastatur im Desktop, VNC)."""
    last_seen = None
    while True:
        try:
            mtime = os.stat(ACTIVITY_FILE).st_mtime
            if last_seen is None:
                last_seen = mtime
            elif mtime > last_seen:
                last_seen = mtime
                if DESKTOP_WAKE:
                    wake("Desktop / VNC")
        except OSError:
            pass
        time.sleep(0.3)

def wake(source=""):
    """Benutzer ist aktiv: Timer zurücksetzen und auf volle Helligkeit gehen."""
    was_dimmed = system_state["target_brightness"] < MAX_BRIGHTNESS
    system_state["last_activity"] = time.time()
    system_state["target_brightness"] = MAX_BRIGHTNESS
    if was_dimmed and source:
        log(f"Aufgeweckt durch: {source}")

def get_config_rotation():
    paths = ["/boot/firmware/config.txt", "/boot/config.txt"]
    for path in paths:
        if os.path.exists(path):
            try:
                with open(path, "r") as f:
                    for line in f:
                        line = line.strip()
                        if not line.startswith("#") and ("display_lcd_rotate" in line or "display_rotate" in line):
                            return int(line.split("=")[1].strip())
            except Exception as err:
                log(f"Fehler {path}: {err}")
    return 0

# --- HARDWARE-PWM SETUP (FLACKERFREI) ---
GPIO.setmode(GPIO.BCM)
GPIO.setwarnings(False)
GPIO.setup(WAKE_PIN, GPIO.OUT)
GPIO.setup(RESET_PIN, GPIO.OUT)

try:
    pwm = HardwarePWM(pwm_channel=0, hz=1000, chip=0)
    init_duty = (1.0 - MAX_BRIGHTNESS) * 100.0
    pwm.start(init_duty)
    log("Hardware-PWM erfolgreich gestartet.")
except Exception as err:
    log(f"Hardware-PWM Fehler: {err}")
    pwm = None

def set_backlight_brightness(brightness):
    if pwm is None:
        return
    try:
        brightness_clamped = max(0.0, min(1.0, brightness))
        duty_cycle = (1.0 - brightness_clamped) * 100.0
        pwm.change_duty_cycle(duty_cycle)
    except Exception as err:
        log(f"Backlight Dimming Error: {err}")

def init_hardware_once():
    GPIO.output(WAKE_PIN, GPIO.HIGH)
    GPIO.output(RESET_PIN, GPIO.LOW)
    time.sleep(0.1)
    GPIO.output(RESET_PIN, GPIO.HIGH)
    time.sleep(0.3)

def get_touch_data(bus, mode):
    # VERSUCH 1: Standard FT5x06 Register-Abfrage
    try:
        data = bus.read_i2c_block_data(0x38, 0x02, 5)
        finger_count = data[0] & 0x0F
        if 0 < finger_count <= 5:
            rx = ((data[1] & 0x0F) << 8) | data[2]
            ry = ((data[3] & 0x0F) << 8) | data[4]
            return True, rx, ry, 2, "STANDARD"
    except Exception:
        pass

    # VERSUCH 2: Polytouch F9-Kommando
    try:
        write_cmd = i2c_msg.write(0x38, [0xF9])
        read_data = i2c_msg.read(0x38, 26)
        bus.i2c_rdwr(write_cmd, read_data)
        data = list(read_data)
        if data[0] == 0xAA and data[1] == 0xAA and data[2] == 0x1A:
            finger_count = data[3] & 0x0F
            if 0 < finger_count <= 5:
                event = (data[5] >> 6) & 0x03
                rx = ((data[5] & 0x0F) << 8) | data[6]
                ry = ((data[7] & 0x0F) << 8) | data[8]
                return True, rx, ry, event, "POLYTOUCH"
    except Exception:
        pass

    return False, 0, 0, 1, mode

def read_axes(dev):
    """Wertebereiche der analogen Achsen eines Geräts merken: code -> [min, max, letzter Wert]."""
    axes = {}
    try:
        for code, info in dev.capabilities(absinfo=True).get(e.EV_ABS, []):
            axes[code] = [info.min, info.max, info.value]
    except Exception:
        pass
    return axes

def is_wake_device(dev):
    """True für reine Wecker-Geräte (siehe WAKE_DEVICE_NAMES)."""
    if any(name in dev.name for name in WAKE_DEVICE_NAMES):
        return True
    try:
        caps = dev.capabilities()
    except Exception:
        return False
    return not any(t in caps for t in (e.EV_KEY, e.EV_REL, e.EV_ABS))


def is_user_action(ev, axes):
    """Unterscheidet echte Eingaben von technischem Rauschen."""
    if ev.type == e.EV_KEY:
        return ev.value in (1, 2)            # Taste gedrückt oder gehalten (nicht losgelassen)
    if ev.type == e.EV_REL:
        return ev.value != 0                 # Maus bewegt, Scrollrad gedreht
    if ev.type == e.EV_ABS:
        axis = axes.get(ev.code)
        if axis is None:
            return True
        lo, hi, last = axis
        span = hi - lo
        if span <= 0:
            return True
        if abs(ev.value - last) >= max(1, span * AXIS_THRESHOLD):
            axis[2] = ev.value
            return True
        return False
    return False                             # SYN, MSC, LED, ... sind keine Benutzereingaben

def usb_input_monitor():
    """Überwacht alle Eingabegeräte (Maus, Tastatur, Gamepad, USB-Touch, ...)
    und weckt die Hintergrundbeleuchtung bei jeder echten Eingabe auf.
    Neu eingesteckte Geräte werden automatisch erkannt, abgezogene entfernt."""
    time.sleep(2)
    devices = {}     # Pfad -> InputDevice
    axes = {}        # Pfad -> Achsen-Infos
    wakers = set()   # Pfade reiner Wecker-Geräte
    last_scan = 0.0

    def drop(path):
        dev = devices.pop(path, None)
        axes.pop(path, None)
        wakers.discard(path)
        if dev is not None:
            log(f"Eingabegerät entfernt: {dev.name}")
            try:
                dev.close()
            except Exception:
                pass

    while True:
        try:
            now = time.time()
            if now - last_scan > 2.0:
                last_scan = now
                current = set(list_devices())
                for path in list(devices):
                    if path not in current:
                        drop(path)
                for path in current - set(devices):
                    try:
                        dev = InputDevice(path)
                    except Exception:
                        continue
                    if any(name in dev.name for name in IGNORE_DEVICE_NAMES):
                        dev.close()
                        continue
                    devices[path] = dev
                    axes[path] = read_axes(dev)
                    if is_wake_device(dev):
                        wakers.add(path)
                        log(f"Wecker-Gerät überwacht: {dev.name}")
                    else:
                        log(f"Eingabegerät überwacht: {dev.name}")

            if not devices:
                time.sleep(1)
                continue

            ready, _, _ = select.select(list(devices.values()), [], [], 1.0)
            for dev in ready:
                try:
                    for ev in dev.read():
                        if dev.path in wakers:
                            if ev.type != e.EV_SYN:
                                wake(dev.name)
                        elif is_user_action(ev, axes.get(dev.path, {})):
                            wake(dev.name)
                except BlockingIOError:
                    pass
                except OSError:
                    drop(dev.path)           # Gerät wurde abgezogen
        except Exception as err:
            log(f"Input-Monitor Fehler: {err}")
            time.sleep(1)

def main():
    global system_state
    load_settings()
    rot = ROTATION if ROTATION is not None else get_config_rotation()
    log(f"Touch-Ausrichtung: {rot * 90}°")

    init_hardware_once()

    cap = {
        e.EV_KEY: [e.BTN_LEFT, e.BTN_RIGHT, e.BTN_TOUCH],
        e.EV_ABS: [(e.ABS_X, AbsInfo(0, 0, BASE_WIDTH, 0, 0, 0)), 
                   (e.ABS_Y, AbsInfo(0, 0, BASE_HEIGHT, 0, 0, 0))]
    }
    ui = UInput(cap, name="Universal-Touch-Pro")
    log(f"Touch-Treiber v{DRIVER_VERSION}: Virtual UInput Device geladen.")

    set_backlight_brightness(MAX_BRIGHTNESS)
    threading.Thread(target=usb_input_monitor, daemon=True).start()
    prepare_activity_file()
    threading.Thread(target=desktop_activity_monitor, daemon=True).start()
    threading.Thread(target=brightness_preview_monitor, daemon=True).start()

    current_brightness = MAX_BRIGHTNESS

    bus = None
    while bus is None:
        try:
            bus = SMBus(1)
        except Exception:
            time.sleep(0.1)

    with bus:
        display_mode = "STANDARD"
        log("Starte Hauptschleife...")
        
        is_touching = False
        touch_start_time = 0
        right_click_fired = False
        
        INTERVAL = 1.0 / 60.0
        smooth_x, smooth_y = None, None
        ALPHA = 0.6 

        while True:
            start_time = time.time()
            try:
                touched, rx, ry, event, new_mode = get_touch_data(bus, display_mode)
                
                if touched:
                    wake("Touchscreen")

                    nx = rx / SENSOR_MAX_X
                    ny = ry / SENSOR_MAX_Y

                    if rot == 1:
                        calc_x = ny * BASE_WIDTH
                        calc_y = BASE_HEIGHT - (nx * BASE_HEIGHT)
                    elif rot == 2:
                        calc_x = BASE_WIDTH - (nx * BASE_WIDTH)
                        calc_y = BASE_HEIGHT - (ny * BASE_HEIGHT)
                    elif rot == 3:
                        calc_x = BASE_WIDTH - (ny * BASE_WIDTH)
                        calc_y = nx * BASE_HEIGHT
                    else:
                        calc_x = nx * BASE_WIDTH
                        calc_y = ny * BASE_HEIGHT

                    if smooth_x is None:
                        smooth_x, smooth_y = calc_x, calc_y
                    else:
                        smooth_x += ALPHA * (calc_x - smooth_x)
                        smooth_y += ALPHA * (calc_y - smooth_y)

                    ui.write(e.EV_ABS, e.ABS_X, int(max(0, min(smooth_x, BASE_WIDTH))))
                    ui.write(e.EV_ABS, e.ABS_Y, int(max(0, min(smooth_y, BASE_HEIGHT))))
                    ui.syn()
                    
                    if not is_touching:
                        ui.write(e.EV_KEY, e.BTN_TOUCH, 1)
                        ui.write(e.EV_KEY, e.BTN_LEFT, 1)
                        ui.syn()
                        is_touching = True
                        touch_start_time = time.time()
                    elif not right_click_fired and (time.time() - touch_start_time) > 2.5:
                        ui.write(e.EV_KEY, e.BTN_RIGHT, 1); ui.syn()
                        ui.write(e.EV_KEY, e.BTN_RIGHT, 0); ui.syn()
                        right_click_fired = True
                                
                else: 
                    if DIM_ENABLED and (time.time() - system_state["last_activity"]) > DIM_TIMEOUT:
                        system_state["target_brightness"] = DIM_BRIGHTNESS
                    
                    if is_touching:
                        ui.write(e.EV_KEY, e.BTN_TOUCH, 0)
                        ui.write(e.EV_KEY, e.BTN_LEFT, 0)
                        ui.syn()
                        is_touching = False
                        smooth_x, smooth_y = None, None
            
            except Exception as err:
                log(f"Loop Exception: {err}")

            preview = system_state["preview"]
            if preview is not None:
                # Live-Vorschau: sofort genau diese Helligkeit, nicht dimmen
                system_state["last_activity"] = time.time()
                if abs(preview - current_brightness) > 0.001:
                    current_brightness = preview
                    set_backlight_brightness(current_brightness)
                diff = 0.0
            else:
                diff = system_state["target_brightness"] - current_brightness
            if abs(diff) > 0.001:
                # schnell aufhellen, langsam abdunkeln - und genau am Ziel anhalten
                step = 0.02 if diff > 0 else -0.005
                if abs(step) > abs(diff):
                    step = diff
                current_brightness += step
                set_backlight_brightness(current_brightness)

            elapsed = time.time() - start_time
            if INTERVAL - elapsed > 0: 
                time.sleep(INTERVAL - elapsed)

if __name__ == "__main__":
    try: 
        main()
    finally: 
        if pwm is not None:
            pwm.stop()
        GPIO.cleanup()
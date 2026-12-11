#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Grafische Einstellungen für den DPI-Touchscreen. Wird von install.sh gestartet: bei
"Benutzerdefiniert" (wenn ein Desktop da ist) und über die Desktop-Verknüpfung
"Display Konfigurieren" (install.sh --gui).

  - Bildrand (Overscan): roter Rahmen mit + / - je Seite, wirksam nach dem Neustart
  - Dimmen: an/aus, Zeit bis zum Dimmen, volle und gedimmte Helligkeit mit Live-Vorschau
    (nur wenn der Touch-Treiber läuft), Standardwerte
  - Bildschirm-Ausrichtung

Aufruf: display_settings.py EINGABE AUSGABE
  EINGABE: KEY=WERT (aktuelle Einstellungen, PANEL_W/PANEL_H, INSTALLED, DEF_*)
  AUSGABE: KEY=WERT (neue Einstellungen) - wird nur bei "Übernehmen" / "Auf 0 setzen" geschrieben
Rückgabe: 0 = übernehmen, 1 = abgebrochen,
          4 = Bildrand auf 0, neu starten (ZERO_REBOOT=now/later), danach Einstellung einmalig öffnen

Läuft als normaler Benutzer, muss mit Python 3.7 (Buster) laufen.
"""
import os
import sys
import tkinter as tk

PREVIEW_DIR = "/run/touch-driver"
PREVIEW_FILE = PREVIEW_DIR + "/brightness-preview"   # liest der Touch-Treiber
READY_FILE = PREVIEW_DIR + "/preview-ready"          # legt der Touch-Treiber an (PID)

FONT = "DejaVu Sans"
COL = {
    "bg": "#15181d", "card": "#23272e", "text": "#e8eaed", "muted": "#9aa0a6",
    "btn": "#343a43", "btn_act": "#4a525e", "accent": "#1e88e5", "ok": "#2e7d32",
    "frame": "#ff3b30", "hint": "#ffb300",
}
SIDES = ("left", "right", "top", "bottom")
SIDE_NAME = {"left": "Links", "right": "Rechts", "top": "Oben", "bottom": "Unten"}
OS_MAX = 200
TIMEOUTS = [5, 10, 15, 30, 45, 60, 90, 120, 180, 300, 600, 900, 1800, 3600, 7200]
ROT_TEXT = ["0°", "90°", "180°", "270°"]


def read_conf(path):
    values = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    values[k.strip()] = v.strip().strip('"')
    except OSError:
        pass
    return values


def to_int(value, default, lo, hi):
    try:
        return max(lo, min(hi, int(float(value))))
    except (TypeError, ValueError):
        return default


def physical_side(side, rot):
    """Seite, wie sie auf dem Bildschirm zu sehen ist -> Seite des Panels (Overscan gilt fürs Panel).
    rot = aktuell angezeigte Drehung im Uhrzeigersinn (0..3)."""
    order = ["top", "right", "bottom", "left"]    # im Uhrzeigersinn
    return order[(order.index(side) + rot) % 4]


def driver_ready():
    """Läuft ein Touch-Treiber, der die Live-Vorschau kann?"""
    try:
        with open(READY_FILE) as f:
            pid = int(f.read().strip() or "0")
    except (OSError, ValueError):
        return False
    return pid > 0 and os.path.exists("/proc/%d" % pid)


class Settings(object):
    def __init__(self, root, conf):
        self.root = root
        self.result = 1
        # --- Werte ---
        self.dim = conf.get("DIM_ENABLED", "1") != "0"
        self.timeout = to_int(conf.get("DIM_TIMEOUT"), 60, 5, 86400)
        self.max_b = to_int(conf.get("MAX_BRIGHTNESS"), 76, 5, 100)
        self.dim_b = to_int(conf.get("DIM_BRIGHTNESS"), 32, 0, 100)
        self.dim_b = min(self.dim_b, self.max_b)
        self.desktop = conf.get("DESKTOP_WAKE", "1")
        self.defaults = {"dim": conf.get("DEF_DIM", "1") != "0",
                         "max_b": to_int(conf.get("DEF_MAX"), 76, 5, 100),
                         "timeout": to_int(conf.get("DEF_TIMEOUT"), 60, 5, 86400),
                         "dim_b": to_int(conf.get("DEF_DIMB"), 32, 0, 100)}
        self.zero_reboot = None
        self.modal = None
        self.rot = to_int(conf.get("ROTATION"), 0, 0, 3)
        self.cur_rot = to_int(conf.get("CURRENT_ROTATION", conf.get("ROTATION")), 0, 0, 3)
        self.installed = conf.get("INSTALLED", "0") == "1"
        self.panel = (to_int(conf.get("PANEL_W"), 800, 100, 4000),
                      to_int(conf.get("PANEL_H"), 480, 100, 4000))
        # Aktuell wirksamer Bildrand (so ist das Bild gerade zu sehen)
        use_os = conf.get("OVERSCAN", "0") == "1"
        keys = {"left": "OVERSCAN_LEFT", "right": "OVERSCAN_RIGHT",
                "top": "OVERSCAN_TOP", "bottom": "OVERSCAN_BOTTOM"}
        self.cur = {}
        for s in SIDES:
            self.cur[s] = to_int(conf.get(keys[s]), 0, 0, OS_MAX) if use_os else 0
        self.new = dict(self.cur)

        # --- Vorschau ---
        self.preview_ok = driver_ready()
        self.preview_val = None
        self.preview_back = None

        # --- Fenster ---
        root.title("Display-Einstellungen")
        root.configure(bg=COL["bg"])
        self.W = root.winfo_screenwidth()
        self.H = root.winfo_screenheight()
        root.geometry("%dx%d+0+0" % (self.W, self.H))
        try:
            root.attributes("-fullscreen", True)
        except tk.TclError:
            pass
        root.protocol("WM_DELETE_WINDOW", self.cancel)
        root.bind("<Escape>", lambda e: self.cancel())
        root.bind("<Configure>", self.on_resize)

        self.canvas = tk.Canvas(root, bg=COL["bg"], highlightthickness=0)
        self.canvas.place(x=0, y=0, relwidth=1, relheight=1)

        self.build_card()
        self.build_side_controls()
        self.show_page("rand")
        self.heartbeat()

    # ---------- Hilfen ----------
    def font(self, size, bold=False):
        return (FONT, size, "bold") if bold else (FONT, size)

    def button(self, parent, text, cmd, w=None, h=None, size=13, bg=None, repeat=False, bold=False):
        b = tk.Button(parent, text=text, command=cmd, font=self.font(size, bold),
                      bg=bg or COL["btn"], fg=COL["text"], activebackground=COL["btn_act"],
                      activeforeground=COL["text"], relief="flat", bd=0, highlightthickness=0,
                      padx=6, pady=4)
        if repeat:   # gedrückt halten = weiterzählen
            b.configure(repeatdelay=450, repeatinterval=90)
        if w is not None:
            b.configure(width=w)
        if h is not None:
            b.configure(height=h)
        return b

    def label(self, parent, text="", size=12, fg=None, bold=False, **kw):
        return tk.Label(parent, text=text, font=self.font(size, bold), bg=kw.pop("bg", COL["card"]),
                        fg=fg or COL["text"], **kw)

    # ---------- Grundaufbau ----------
    def card_box(self):
        margin_x = 118 if self.W >= 640 else 96
        margin_y = 92 if self.H >= 400 else 80
        return margin_x, margin_y, self.W - 2 * margin_x, self.H - 2 * margin_y

    def build_card(self):
        x, y, w, h = self.card_box()
        self.card = tk.Frame(self.root, bg=COL["card"])
        self.card.place(x=x, y=y, width=w, height=h)

        tabs = tk.Frame(self.card, bg=COL["card"])
        tabs.pack(side="top", fill="x", padx=6, pady=(6, 2))
        self.tab_btn = {}
        narrow = w < 420     # Hochformat (90°/270°)
        tab_text = (("rand", "Rand"), ("dimm", "Dimmen"), ("dreh", "Drehen")) if narrow else \
            (("rand", "Bildrand"), ("dimm", "Dimmen"), ("dreh", "Drehen"))
        for key, text in tab_text:
            b = self.button(tabs, text, lambda k=key: self.show_page(k), size=11 if narrow else 12)
            b.pack(side="left", expand=True, fill="x", padx=2)
            self.tab_btn[key] = b

        bottom = tk.Frame(self.card, bg=COL["card"])
        bottom.pack(side="bottom", fill="x", padx=6, pady=6)
        self.button(bottom, "Abbrechen", self.cancel, size=12).pack(side="left", expand=True, fill="x", padx=2)
        self.button(bottom, "Übernehmen" if narrow else "Übernehmen und installieren", self.apply, size=12, bg=COL["ok"],
                    bold=True).pack(side="left", expand=True, fill="x", padx=2)

        self.body = tk.Frame(self.card, bg=COL["card"])
        self.body.pack(side="top", fill="both", expand=True, padx=10, pady=2)
        self.scales = {}
        self.pages = {"rand": self.page_rand(), "dimm": self.page_dimm(), "dreh": self.page_dreh()}
        self.scales["max"][0].set(self.max_b)
        self.scales["dim"][0].set(self.dim_b)
        self.update_bright_labels()

    def show_page(self, key):
        self.page = key
        for k, p in self.pages.items():
            p.pack_forget()
            self.tab_btn[k].configure(bg=COL["accent"] if k == key else COL["btn"])
        self.pages[key].pack(fill="both", expand=True)
        for g in self.side_groups.values() if hasattr(self, "side_groups") else []:
            if key == "rand":
                g["frame"].place(**g["pos"])
            else:
                g["frame"].place_forget()
        if key == "dimm":
            self.set_preview(self.max_b)
        else:
            self.stop_preview()
        self.draw_frame()

    def on_resize(self, event):
        if event.widget is not self.root:
            return
        if (event.width, event.height) != (self.W, self.H) and event.width > 200 and event.height > 200:
            self.W, self.H = event.width, event.height
            x, y, w, h = self.card_box()
            self.card.place_configure(x=x, y=y, width=w, height=h)
            self.place_side_controls()
            self.draw_frame()

    # ---------- Seite Bildrand ----------
    def page_rand(self):
        p = tk.Frame(self.body, bg=COL["card"])
        self.label(p, "Bildrand einstellen", 14, bold=True).pack(anchor="w", pady=(4, 2))
        text = ("Mit + und − an jeder Seite den roten Rahmen genau an den Rand des sichtbaren "
                "Bildes schieben.  + = Rand größer,  − = Rand kleiner.\n"
                "Wirksam nach dem Neustart des Pi.")
        if not self.installed:
            text += ("\nErstinstallation: der Rand wird erst auf 0 gesetzt. Nach dem Neustart öffnet "
                     "sich diese Einstellung einmalig von selbst.")
        self.label(p, text, 11, fg=COL["muted"], justify="left", anchor="w",
                   wraplength=self.card_box()[2] - 30).pack(anchor="w", fill="x")
        self.os_info = self.label(p, "", 11, justify="left", anchor="w")
        self.os_info.pack(anchor="w", pady=(6, 2))
        row = tk.Frame(p, bg=COL["card"])
        row.pack(anchor="w", pady=4)
        self.button(row, "Zurücksetzen", self.reset_os, size=11).pack(side="left", padx=(0, 6))
        self.button(row, "Auf 0 setzen", self.zero_os, size=11).pack(side="left")
        return p

    def build_side_controls(self):
        self.side_groups = {}
        for side in SIDES:
            f = tk.Frame(self.root, bg=COL["bg"])
            vertical = side in ("left", "right")
            plus = self.button(f, "+", lambda s=side: self.change_os(s, 1), w=2, size=18, bold=True, repeat=True)
            minus = self.button(f, "−", lambda s=side: self.change_os(s, -1), w=2, size=18, bold=True, repeat=True)
            val = tk.Label(f, text="", font=self.font(11, True), bg=COL["bg"], fg=COL["text"], width=7)
            if vertical:
                plus.pack(side="top", pady=2)
                val.pack(side="top")
                minus.pack(side="top", pady=2)
            else:
                minus.pack(side="left", padx=2)
                val.pack(side="left")
                plus.pack(side="left", padx=2)
            self.side_groups[side] = {"frame": f, "val": val, "pos": {}}
        self.place_side_controls()

    def place_side_controls(self):
        mx, my = self.card_box()[0], self.card_box()[1]
        pos = {"left": dict(x=mx // 2, y=self.H // 2, anchor="center"),
               "right": dict(x=self.W - mx // 2, y=self.H // 2, anchor="center"),
               "top": dict(x=self.W // 2, y=my // 2, anchor="center"),
               "bottom": dict(x=self.W // 2, y=self.H - my // 2, anchor="center")}
        for side, g in self.side_groups.items():
            g["pos"] = pos[side]
            if getattr(self, "page", "rand") == "rand":
                g["frame"].place(**pos[side])

    def change_os(self, side, step):
        ps = physical_side(side, self.cur_rot)
        self.new[ps] = max(0, min(OS_MAX, self.new[ps] + step))
        self.draw_frame()

    def reset_os(self):
        self.new = dict(self.cur)
        self.draw_frame()

    def zero_os(self):
        """Alle Ränder auf 0. Ist jetzt ein Rand aktiv, muss der Pi dafür neu starten: nachfragen."""
        self.new = dict((s, 0) for s in SIDES)
        self.draw_frame()
        if any(self.cur[s] for s in SIDES):
            self.show_zero_dialog()

    def show_zero_dialog(self):
        if self.modal is not None:
            return
        w = min(self.W - 40, 540)
        m = tk.Frame(self.root, bg=COL["card"], highlightthickness=3, highlightbackground=COL["hint"])
        m.place(x=self.W // 2, y=self.H // 2, width=w, anchor="center")
        self.modal = m
        self.label(m, "Bildrand auf 0 setzen", 14, bold=True).pack(anchor="w", padx=14, pady=(12, 4))
        self.label(m, "Alle Ränder werden auf 0 gestellt und installiert. Damit das wirkt, muss der Pi "
                      "neu gestartet werden.\nNach dem Neustart öffnet sich diese Einstellung einmalig "
                      "automatisch, dann den Rahmen an den Bildschirm anpassen.",
                   11, fg=COL["text"], justify="left", wraplength=w - 30).pack(anchor="w", padx=14)
        row = tk.Frame(m, bg=COL["card"])
        row.pack(fill="x", padx=10, pady=12)
        self.button(row, "Abbrechen", self.close_zero_dialog, size=11).pack(side="left", expand=True, fill="x", padx=3)
        self.button(row, "Später neu starten", lambda: self.zero_done("later"), size=11).pack(
            side="left", expand=True, fill="x", padx=3)
        self.button(row, "Jetzt neu starten", lambda: self.zero_done("now"), size=11, bg=COL["ok"],
                    bold=True).pack(side="left", expand=True, fill="x", padx=3)
        m.lift()

    def close_zero_dialog(self):
        if self.modal is not None:
            self.modal.destroy()
            self.modal = None
        self.reset_os()

    def zero_done(self, when):
        self.zero_reboot = when
        self.result = 4
        self.close()

    def draw_frame(self):
        c = self.canvas
        c.delete("all")
        if getattr(self, "page", "") != "rand":
            return
        # Bildpunkte am Bildschirm je Pixel Bildrand (Panel-Pixel); Firmware skaliert das Bild
        pw, ph = self.panel
        if self.cur_rot in (1, 3):
            pw, ph = ph, pw
        a = {s: physical_side(s, self.cur_rot) for s in SIDES}
        sx = float(self.W) / max(1, pw - self.cur[a["left"]] - self.cur[a["right"]])
        sy = float(self.H) / max(1, ph - self.cur[a["top"]] - self.cur[a["bottom"]])
        inset, later = {}, {}
        for s in SIDES:
            delta = self.new[a[s]] - self.cur[a[s]]
            scale = sx if s in ("left", "right") else sy
            inset[s] = int(round(max(0, delta) * scale))
            later[s] = -delta if delta < 0 else 0
        lw = 3
        x0 = inset["left"] + lw // 2
        y0 = inset["top"] + lw // 2
        x1 = self.W - 1 - inset["right"] - lw // 2
        y1 = self.H - 1 - inset["bottom"] - lw // 2
        c.create_line(x0, y0, x1, y0, fill=COL["hint"] if later["top"] else COL["frame"], width=lw,
                      dash=(8, 4) if later["top"] else None)
        c.create_line(x0, y1, x1, y1, fill=COL["hint"] if later["bottom"] else COL["frame"], width=lw,
                      dash=(8, 4) if later["bottom"] else None)
        c.create_line(x0, y0, x0, y1, fill=COL["hint"] if later["left"] else COL["frame"], width=lw,
                      dash=(8, 4) if later["left"] else None)
        c.create_line(x1, y0, x1, y1, fill=COL["hint"] if later["right"] else COL["frame"], width=lw,
                      dash=(8, 4) if later["right"] else None)
        # Kleinerer Rand als jetzt: Linie bleibt am Rand, Hinweis anzeigen
        f = self.font(9)
        if later["top"]:
            c.create_text(self.W // 4, y0 + 12, text="%d px mehr Bild – nach Neustart sichtbar" % later["top"],
                          fill=COL["hint"], font=f)
        if later["bottom"]:
            c.create_text(self.W // 4, y1 - 12, text="%d px mehr Bild – nach Neustart sichtbar" % later["bottom"],
                          fill=COL["hint"], font=f)
        if later["left"]:
            c.create_text(x0 + 10, self.H // 4, text="%d px mehr\nnach Neustart" % later["left"],
                          fill=COL["hint"], font=f, anchor="w")
        if later["right"]:
            c.create_text(x1 - 10, self.H // 4, text="%d px mehr\nnach Neustart" % later["right"],
                          fill=COL["hint"], font=f, anchor="e")
        for s, g in self.side_groups.items():
            g["val"].configure(text="%s\n%d px" % (SIDE_NAME[s], self.new[a[s]]))
        self.os_info.configure(text="Neu (px):     L %d · R %d · O %d · U %d\n"
                                    "Bisher (px): L %d · R %d · O %d · U %d"
                               % tuple([self.new[s] for s in SIDES] + [self.cur[s] for s in SIDES]))

    # ---------- Seite Helligkeit ----------
    def slider(self, parent, key, text, lo):
        """Überschrift mit Wert, darunter  −  [Regler]  +"""
        length = self.card_box()[2] - 140
        head = tk.Frame(parent, bg=COL["card"])
        head.pack(fill="x", pady=(2, 0))
        self.label(head, text, 12, bold=True, anchor="w").pack(side="left")
        val = self.label(head, "", 12, bold=True)
        val.pack(side="left", padx=8)
        row = tk.Frame(parent, bg=COL["card"])
        row.pack(fill="x", pady=(0, 2))
        self.button(row, "−", lambda: self.step_bright(key, -1), w=2, size=12, repeat=True).pack(side="left")
        sc = tk.Scale(row, from_=lo, to=100, orient="horizontal", resolution=1, showvalue=0,
                      length=max(120, length), width=28, sliderlength=44, bd=0, highlightthickness=0,
                      bg=COL["btn_act"], troughcolor=COL["bg"], activebackground=COL["accent"],
                      command=lambda v: self.on_scale(key, v))
        sc.pack(side="left", padx=6)
        self.button(row, "+", lambda: self.step_bright(key, 1), w=2, size=12, repeat=True).pack(side="left")
        self.scales[key] = (sc, val)

    def preview_hint(self, parent, text):
        if self.preview_ok:
            t, fg = text, COL["muted"]
        else:
            t, fg = "Keine Live-Vorschau: der Touch-Treiber läuft noch nicht.", COL["hint"]
        self.label(parent, t, 10, fg=fg, justify="left",
                   wraplength=self.card_box()[2] - 30).pack(anchor="w", pady=(2, 0))

    def update_bright_labels(self):
        self.scales["max"][1].configure(text="%d %%" % self.max_b)
        self.scales["dim"][1].configure(text="%d %%" % self.dim_b)

    def step_bright(self, key, step):
        sc = self.scales[key][0]
        sc.set(int(sc.get()) + step)    # ruft on_scale auf

    def on_scale(self, key, value):
        v = int(float(value))
        if key == "max":
            self.max_b = v
            if self.dim_b > v:          # gedimmt nie heller als voll
                self.dim_b = v
                self.scales["dim"][0].set(v)
            self.set_preview(v)
        else:
            if v > self.max_b:
                self.scales["dim"][0].set(self.max_b)
                return
            self.dim_b = v
            self.set_preview(v)
            if self.preview_back:
                self.root.after_cancel(self.preview_back)
            self.preview_back = self.root.after(3000, self.preview_full)
        self.update_bright_labels()

    def preview_full(self):
        self.preview_back = None
        if self.page == "dimm":
            self.set_preview(self.max_b)

    def set_preview(self, percent):
        if not self.preview_ok or getattr(self, "page", "") != "dimm":
            return
        self.preview_val = percent
        self.write_preview()

    def write_preview(self):
        if self.preview_val is None:
            return
        tmp = "%s.%d" % (PREVIEW_FILE, os.getpid())
        try:
            with open(tmp, "w") as f:
                f.write("%d\n" % self.preview_val)
            os.replace(tmp, PREVIEW_FILE)
        except OSError:
            try:
                os.unlink(tmp)
            except OSError:
                pass

    def stop_preview(self):
        self.preview_val = None
        if self.preview_back:
            self.root.after_cancel(self.preview_back)
            self.preview_back = None
        try:
            if os.path.isfile(PREVIEW_FILE) and os.stat(PREVIEW_FILE).st_uid == os.getuid():
                os.unlink(PREVIEW_FILE)
        except OSError:
            pass

    def heartbeat(self):
        # Der Treiber verwirft eine Vorschau, die älter als 3 s ist (falls dieses Fenster abstürzt)
        if self.preview_val is not None:
            self.write_preview()
        self.root.after(1000, self.heartbeat)

    # ---------- Seite Dimmen ----------
    def page_dimm(self):
        p = tk.Frame(self.body, bg=COL["card"])
        narrow = self.card_box()[2] < 420
        lw = 11 if narrow else 20
        row = tk.Frame(p, bg=COL["card"])
        row.pack(fill="x", pady=(2, 1))
        self.label(row, "Auto-Dimmen" if narrow else "Automatisch dimmen", 12, bold=True, width=lw,
                   anchor="w").pack(side="left")
        self.dim_btn = self.button(row, "", self.toggle_dim, w=5, size=12, bold=True)
        self.dim_btn.pack(side="left")
        if not narrow:
            self.button(row, "Standard", self.reset_dimm, size=11).pack(side="right")

        row = tk.Frame(p, bg=COL["card"])
        row.pack(fill="x", pady=1)
        self.label(row, "Dimmen nach", 12, bold=True, width=lw, anchor="w").pack(side="left")
        self.to_minus = self.button(row, "−", lambda: self.step_timeout(-1), w=2, size=12 if narrow else 14, repeat=True)
        self.to_minus.pack(side="left")
        self.to_val = self.label(row, "", 12, bold=True, width=5 if narrow else 10)
        self.to_val.pack(side="left")
        self.to_plus = self.button(row, "+", lambda: self.step_timeout(1), w=2, size=12 if narrow else 14, repeat=True)
        self.to_plus.pack(side="left")

        self.slider(p, "max", "Volle Helligkeit", 5)
        self.slider(p, "dim", "Gedimmte Helligkeit", 0)
        if not self.preview_ok or narrow:
            self.preview_hint(p, "Live-Vorschau; „Gedimmt“ geht nach 3 s wieder auf volle Helligkeit.")
        if narrow:
            self.button(p, "Standardwerte", self.reset_dimm, size=11).pack(anchor="w", pady=(8, 0))
        self.update_dimm()
        return p

    def reset_dimm(self):
        """Dimmen und Helligkeit auf Standardwerte (wie Schnellinstallation)."""
        self.scales["max"][0].set(self.defaults["max_b"])
        self.max_b = self.defaults["max_b"]
        self.dim = self.defaults["dim"]
        self.timeout = self.defaults["timeout"]
        self.update_dimm()
        self.dim_b = min(self.defaults["dim_b"], self.max_b)
        self.scales["dim"][0].set(self.dim_b)
        self.update_bright_labels()

    # ---------- Seite Drehen ----------
    def page_dreh(self):
        p = tk.Frame(self.body, bg=COL["card"])
        row = tk.Frame(p, bg=COL["card"])
        row.pack(fill="x", pady=(12, 2))
        self.label(row, "Bildschirm-Ausrichtung", 12, bold=True, anchor="w").pack(side="left")
        row = tk.Frame(p, bg=COL["card"])
        row.pack(fill="x", pady=2)
        self.rot_btn = []
        for r in range(4):
            b = self.button(row, ROT_TEXT[r], lambda r=r: self.set_rot(r), size=12, bold=True)
            b.pack(side="left", expand=True, fill="x", padx=2)
            self.rot_btn.append(b)
        self.label(p, "Drehung im Uhrzeigersinn, wirksam nach dem Neustart. Der Touch dreht mit.", 10,
                   fg=COL["muted"], anchor="w", justify="left", wraplength=self.card_box()[2] - 30).pack(anchor="w", pady=(4, 0))
        self.update_rot()
        return p

    def toggle_dim(self):
        self.dim = not self.dim
        self.update_dimm()

    def step_timeout(self, step):
        if step > 0:
            bigger = [t for t in TIMEOUTS if t > self.timeout]
            self.timeout = bigger[0] if bigger else self.timeout
        else:
            smaller = [t for t in TIMEOUTS if t < self.timeout]
            self.timeout = smaller[-1] if smaller else self.timeout
        self.update_dimm()

    def set_rot(self, r):
        self.rot = r
        self.update_rot()

    def update_rot(self):
        for r, b in enumerate(self.rot_btn):
            b.configure(bg=COL["accent"] if r == self.rot else COL["btn"])

    def update_dimm(self):
        self.dim_btn.configure(text="AN" if self.dim else "AUS", bg=COL["ok"] if self.dim else COL["btn"])
        t = self.timeout
        if t < 60:
            txt = "%d s" % t
        elif t % 60 == 0 and t < 3600:
            txt = "%d min" % (t // 60)
        elif t % 3600 == 0:
            txt = "%d h" % (t // 3600)
        else:
            txt = "%d s" % t
        self.to_val.configure(text=txt, fg=COL["text"] if self.dim else COL["muted"])
        state = "normal" if self.dim else "disabled"
        self.to_minus.configure(state=state)
        self.to_plus.configure(state=state)

    # ---------- Ende ----------
    def values(self):
        use_os = any(self.new[s] > 0 for s in SIDES)
        return [
            ("DIM_ENABLED", "1" if self.dim else "0"),
            ("DIM_TIMEOUT", str(self.timeout)),
            ("MAX_BRIGHTNESS", str(self.max_b)),
            ("DIM_BRIGHTNESS", str(min(self.dim_b, self.max_b))),
            ("DESKTOP_WAKE", "0" if self.desktop == "0" else "1"),
            ("ROTATION", str(self.rot)),
            ("OVERSCAN", "1" if use_os else "0"),
            ("OVERSCAN_LEFT", str(self.new["left"])),
            ("OVERSCAN_RIGHT", str(self.new["right"])),
            ("OVERSCAN_TOP", str(self.new["top"])),
            ("OVERSCAN_BOTTOM", str(self.new["bottom"])),
        ]

    def apply(self):
        self.result = 0
        self.close()

    def cancel(self):
        self.result = 1
        self.close()

    def close(self):
        self.stop_preview()
        self.root.destroy()


def main():
    if len(sys.argv) != 3:
        sys.stderr.write("Aufruf: display_settings.py EINGABE AUSGABE\n")
        return 2
    conf = read_conf(sys.argv[1])
    try:
        root = tk.Tk()
    except tk.TclError as err:
        sys.stderr.write("Kein Desktop: %s\n" % err)
        return 3
    app = Settings(root, conf)
    try:
        root.mainloop()
    finally:
        app.stop_preview()
    if app.result in (0, 4):
        with open(sys.argv[2], "w") as f:
            for k, v in app.values():
                f.write("%s=%s\n" % (k, v))
            if app.result == 4:
                f.write("ZERO_REBOOT=%s\n" % app.zero_reboot)
    return app.result


if __name__ == "__main__":
    sys.exit(main())

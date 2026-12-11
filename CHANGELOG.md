# Changelog

## 3.6.1 – 11.12.2026
- Erstinstallation: Bildrand immer 0 (egal was gewählt wurde). Nach dem Neustart öffnet sich einmalig
  „Display Konfigurieren“, dort den Rand passend zum Bildschirm einstellen. Bei Updates bleibt der
  gespeicherte Rand und es öffnet sich nichts.

## 3.6.0 – 11.12.2026
- Einstellungsfenster: nur noch die Reiter Bildrand | Dimmen | Drehen. Unter „Dimmen“ liegen
  Dimmen an/aus, Dimmen nach, volle und gedimmte Helligkeit (Live-Vorschau) und „Standard“
  (setzt alles davon auf die Werte der Schnellinstallation).
- Desktop-Verknüpfung **„Display Konfigurieren“** mit eigenem Symbol wird automatisch angelegt und
  öffnet das Einstellungsfenster (`/opt/touch-driver/display_konfigurieren.sh` → `install.sh --gui`).
  „Übernehmen“ ändert dort **nur die Einstellungen und funktioniert ohne Internet** (`--apply`):
  kein apt, kein Download, keine neue Version – genutzt werden die bei der letzten Installation
  abgelegten Dateien in `/opt/touch-driver/files`. `python3-tk` wird bei der Installation mitinstalliert.
- „Bildrand auf 0“: die Einstellung nach dem Neustart startet über dieselbe Verknüpfung.

## 3.5.0 – 11.12.2026
- Einstellungsfenster mit vier Reitern: Bildrand | Helligkeit | Dimmen | Drehen
- „Dimmen“: Automatisch dimmen, Dimmen nach, gedimmte Helligkeit (Live-Vorschau) und Button
  „Standard“ (Werte der Schnellinstallation)
- „Bildrand“: Button „Auf 0 setzen“ – alle Ränder 0, installieren, Auswahl „Jetzt neu starten“ /
  „Später neu starten“. Nach dem nächsten Start öffnet sich die Bildrand-Einstellung einmalig von
  selbst (Autostart `~/.config/autostart/touch-display-rand-once.desktop`, löscht sich beim Start).
- Installer: neuer Aufruf `install.sh --rand` (öffnet gleich das Einstellungsfenster)

## 3.4.1 – 11.12.2026
- Bookworm/Trixie: Bildrand wirkt jetzt. Mit `vc4-fkms-v3d` liest die Firmware `overscan_*` zwar,
  der Desktop ignoriert es aber. Der Bildrand wird dort über den Grafiktreiber gesetzt:
  `video=DSI-1:800x480,margin_left=…,margin_right=…,margin_top=…,margin_bottom=…` in
  `cmdline.txt` (Backup vor jeder Änderung); in der config.txt steht dann `disable_overscan=1`.
  Buster/Bullseye unverändert über `overscan_*` in der config.txt.
- Einstellungsfenster: „Bisher“ ist der seit dem Start wirklich aktive Rand (Trixie aus
  `/proc/cmdline`, Buster aus `vcgencmd get_config`), nicht nur der gespeicherte Wert.

## 3.4.0 – 11.12.2026
- „Benutzerdefiniert“ grafisch (`display_settings.py`), wenn der Installer auf dem Desktop läuft:
  - Bildrand mit Rahmen und + / − je Seite (Overscan in der config.txt, wirksam nach dem Neustart)
  - Helligkeit voll / gedimmt mit Schiebereglern und Live-Vorschau
  - Dimmen an/aus, Zeit bis zum Dimmen, Bildschirm-Ausrichtung
  - ohne Desktop (SSH) weiter das Textmenü
- Touch-Treiber 1.6.0: Live-Vorschau der Helligkeit über `/run/touch-driver/brightness-preview`
  (gilt nur, solange das Einstellungsfenster sie alle 1 s erneuert; danach normale Helligkeit).
  Läuft noch ein älterer Treiber, erneuert der Installer ihn vor dem Öffnen des Fensters.

## 3.3.2
- Stand vor diesem Changelog (siehe `backups/v3.3.2/`)

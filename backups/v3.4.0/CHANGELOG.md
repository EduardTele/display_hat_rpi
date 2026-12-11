# Changelog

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

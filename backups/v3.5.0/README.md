# Pi Touchscreen (DPI über GPIO)

Installation und Update mit einem Befehl:

```bash
curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | bash
```

Unterstützt Raspberry Pi OS Buster, Bullseye, Bookworm und Trixie (32 und 64 Bit).

Im Menü gibt es:

- **Schnellinstallation** – Standardwerte: Dimmen nach 60 s, volle Helligkeit 76 %, gedimmt 32 %, Aufhellen auch bei Desktop-/VNC-Aktivität
- **Benutzerdefiniert** – alle Einstellungen einzeln anpassen (Helligkeit, Dimmen, Bildschirm-Ausrichtung 0/90/180/270°, Bildrand)
  - Mit Desktop (Installer im Terminal auf dem Pi gestartet, z. B. über den Updater) öffnet sich ein
    **grafisches Fenster**:
    - **Bildrand:** roter Rahmen mit **+ / −** an jeder Seite (+ = Rand größer). Den Rahmen an die
      Kanten des sichtbaren Bildes schieben. Wird der Rand kleiner als jetzt, bleibt die Linie am
      Bildschirmrand (gelb gestrichelt, „nach Neustart sichtbar“). Wirksam nach dem nächsten Neustart.
      Buster/Bullseye: `overscan_*` in der config.txt. Bookworm/Trixie: `video=…,margin_…` in der
      `cmdline.txt` (dort wirkt `overscan_*` nicht auf den Desktop).
    - **Auf 0 setzen:** alle Ränder 0 und Neustart (jetzt oder später). Nach dem Neustart öffnet sich
      die Bildrand-Einstellung einmalig automatisch zum Einstellen.
    - **Helligkeit:** Schieberegler für die volle Helligkeit mit **Live-Vorschau** (nur wenn
      der Touch-Treiber schon läuft, also beim Update; beim Einstellen von „Gedimmt“ geht die Anzeige
      nach 3 s wieder auf volle Helligkeit).
    - **Dimmen:** Dimmen an/aus, Zeit bis zum Dimmen, gedimmte Helligkeit, Button „Standard“.
    - **Drehen:** Ausrichtung 0/90/180/270°.
  - Ohne Desktop (z. B. über SSH) gibt es wie bisher das Textmenü.
- **Update** (wenn schon installiert) – gespeicherte Einstellungen behalten

Die Einstellungen stehen in `/etc/touch-driver.conf` und bleiben bei Updates erhalten.
Bei einem Update werden in der config.txt nur die Display-Einstellungen erneuert, andere Einträge bleiben erhalten. Vor jeder Änderung wird ein Backup angelegt.

Die Versionsnummer des Projekts steht in `version.xml` – bei jeder Änderung erhöhen, damit der Updater sie meldet.
Änderungen: `CHANGELOG.md`, ältere Stände in `backups/`.

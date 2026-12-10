# Pi Touchscreen (DPI über GPIO)

Installation und Update mit einem Befehl:

```bash
curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | bash
```

Unterstützt Raspberry Pi OS Buster, Bullseye, Bookworm und Trixie (32 und 64 Bit).

Im Menü gibt es:

- **Schnellinstallation** – Standardwerte: Dimmen nach 60 s, volle Helligkeit 76 %, gedimmt 32 %, Aufhellen auch bei Desktop-/VNC-Aktivität
- **Benutzerdefiniert** – alle Einstellungen einzeln anpassen (Helligkeit, Dimmen, Bildschirm-Ausrichtung 0/90/180/270°, Bildrand)
- **Update** (wenn schon installiert) – gespeicherte Einstellungen behalten

Die Einstellungen stehen in `/etc/touch-driver.conf` und bleiben bei Updates erhalten.
Bei einem Update werden in der config.txt nur die Display-Einstellungen erneuert, andere Einträge bleiben erhalten. Vor jeder Änderung wird ein Backup angelegt.

Die Versionsnummer des Projekts steht in `version.xml` – bei jeder Änderung erhöhen, damit der Updater sie meldet.

### Privates Repo

Ist dieses Repo privat, lädt der Installer alle Dateien mit dem GitHub-Schlüssel aus
`EWP_GITHUB_TOKEN` (vom Updater übergeben) oder aus `~/.config/ewp-updater/github.key`
(eingelesen per GitUSB, siehe `setup_ewp_rpi`). Ohne Schlüssel funktioniert es wie bisher bei
öffentlichem Repo. Start im Terminal bei privatem Repo:

```bash
curl -sSL -H "Authorization: token $(cat ~/.config/ewp-updater/github.key)" https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | bash
```

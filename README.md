# Pi Touchscreen (DPI über GPIO)

Installation und Update mit einem Befehl:

```bash
curl -sSL https://raw.githubusercontent.com/EduardTele/display_hat_rpi/main/install.sh | sudo bash
```

Unterstützt Raspberry Pi OS Buster, Bullseye, Bookworm und Trixie (32 und 64 Bit).
Das Skript erkennt die Version selbst und stellt bei alten Versionen die Paketquellen automatisch auf das Legacy-Archiv um.
Bei einem Update werden nur die Display-Einstellungen erneuert, andere Einträge in der config.txt bleiben erhalten. Vor jeder Änderung wird ein Backup angelegt.

## Einstellungen Hintergrundbeleuchtung

Beim Installieren bzw. Aktualisieren fragt das Skript:

- ob automatisch gedimmt werden soll,
- nach wie vielen Sekunden ohne Eingabe (Standard: 60),
- ob auch Aktivität im Desktop aufhellt (z. B. Maus über VNC, in allen Programmen).

Enter übernimmt jeweils die Vorauswahl. Die Werte stehen in `/etc/touch-driver.conf` und bleiben bei Updates erhalten.

# Nextcloud-Installation für den Raspberry Pi

Installationsskript für Nextcloud (LinuxServer.io) mit PostgreSQL 18 und
Redis 8 per Docker Compose.

#################################################################
Bisher ohne Domain und nur für die interne Verwendeung angedacht.
#################################################################

## Voraussetzungen

- Raspberry Pi 4 oder 5 mit Raspberry Pi OS Trixie Lite (64 Bit)
- HDD für die Nutzerdaten, mit ext4 formatiert und fest eingebunden
- feste IP-Adresse (z. B. im Router eingestellt)
- Port 443 ist frei

Fehlt Docker, bietet das Skript die Installation an.
Es formatiert und löscht keine Laufwerke.

## Installation

```bash
wget https://raw.githubusercontent.com/knilix/nextcloud-install/main/nextcloud-install.sh
sudo bash nextcloud-install.sh
```

Abgefragt werden:

- Datenverzeichnis (Vorgabe: `/mnt/NextcloudData`)
- IP-Adresse
- Name und Passwort des Admin-Kontos

Die Passwörter für Datenbank und Redis werden zufällig erzeugt.
Am Ende zeigt das Skript die Adresse für den Browser an.

## Nach der Installation

Als Admin anmelden und unter **Konten** einen Benutzer für den Alltag
anlegen. Den Admin nur zur Verwaltung verwenden.

## Verzeichnisse

| Pfad | Inhalt |
|---|---|
| `/opt/dockervolumes/nextcloud` | `docker-compose.yml` und `.env` |
| `/var/lib/NextcloudDB` | Datenbank |
| `/var/lib/NextcloudConfig` | Nextcloud-Konfiguration |
| `/mnt/NextcloudData` | Nutzerdaten |

## Wichtig
- Für eine Sicherung werden alle vier Verzeichnisse benötigt.
- Nutzung auf eigene Verantwortung.

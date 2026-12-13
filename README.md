## Teil 1 – Nextcloud-Installation für den Raspberry Pi

(nextcloud-install.sh)

Die Installationsanleitung wurde primär für den Raspberry Pi erstellt.
Die Funktion wurde zusätzlich in einem x64-Proxmox-LXC und einer x64-Proxmox-VM getestet.

Hinweis: Der Betrieb von Docker innerhalb eines Proxmox-LXC-Containers ist möglich,
wird jedoch aufgrund möglicher Einschränkungen und zusätzlicher Komplexität nicht uneingeschränkt empfohlen.
Für einen regulären Docker-Betrieb ist eine dedizierte VM die empfehlenswertere Variante.


Installationsskript für Nextcloud (LinuxServer.io) mit PostgreSQL 18 und
Redis 8 per Docker Compose.


Bisher ohne Domain und nur für die interne Verwendeung angedacht.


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
#
#
#
#
## Teil 2: Zugriff von außen
# (nextcloud-extern.sh)

### Voraussetzungen

- Teil 1 ist installiert
- Nginx Proxy Manager ist eingerichtet und läuft auf einem anderen Gerät
- eine Domain, die auf den Internetanschluss zeigt (ggf. per DynDNS)
- der Router leitet Port 80 und 443 nur an den Nginx Proxy Manager weiter
- eine öffentliche IPv4-Adresse (bei DS-Lite reicht die Portfreigabe nicht)

### Einrichtung

```bash
wget https://raw.githubusercontent.com/knilix/nextcloud-install/main/nextcloud-extern.sh
sudo bash nextcloud-extern.sh
```

Abgefragt werden die IP des Nginx Proxy Managers und die Domain. Am Ende
zeigt das Skript die Werte, die im Nginx Proxy Manager einzutragen sind.

### Rückgängig machen

```bash
sudo bash nextcloud-extern.sh --undo
```

### Zwei-Faktor-Anmeldung (optional)

Das Skript richtet keine Zwei-Faktor-Anmeldung ein. Wer sie nutzen möchte,
kann sie selbst in den persönlichen Einstellungen unter **Sicherheit**
einrichten. Wird sie dort nicht angeboten, muss der Admin unter **Apps**
zuerst „Two-Factor TOTP Provider“ aktivieren. Backup-Codes nicht vergessen.

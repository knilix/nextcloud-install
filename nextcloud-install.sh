#!/usr/bin/env bash
# =============================================================================
#
#  Maintainer: @knilix (https://github.com/knilix)
#
#  Nextcloud-Installation für Raspberry Pi 4/5 (Raspberry Pi OS Trixie, 64 Bit)
#  Nextcloud (LinuxServer.io) + PostgreSQL 18 + Redis 8 per Docker Compose
#
#  Aufruf:  sudo bash nextcloud-install.sh
#
#  Das Skript formatiert und löscht nichts. Die HDD muss bereits formatiert
#  (ext4) und fest eingebunden sein.
# =============================================================================
set -Eeuo pipefail

readonly STACK_DIR="/opt/dockervolumes/nextcloud"
readonly DB_DIR="/var/lib/NextcloudDB"
readonly CONFIG_DIR="/var/lib/NextcloudConfig"
readonly DEFAULT_DATA_DIR="/mnt/NextcloudData"
readonly ENV_FILE="$STACK_DIR/.env"
readonly COMPOSE_FILE="$STACK_DIR/docker-compose.yml"
readonly TITLE="Nextcloud-Installation"

DATA_DIR="" SERVER_IP=""
DB_PASS="" REDIS_PASS="" ADMIN_PASS=""
ADMIN_USER="admin"

# ---------------------------------------------------------------- Hilfsfunktionen
info()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mHinweis:\033[0m %s\n' "$*"; }
die()   { printf '\n\033[1;31mFehler:\033[0m %s\n' "$*" >&2; exit 1; }
abort() { die "Abgebrochen. Du kannst das Skript jederzeit erneut starten."; }

trap 'die "Schritt in Zeile $LINENO fehlgeschlagen. Die Meldung darüber zeigt die Ursache. Logs: sudo docker logs nextcloud"' ERR

ui()      { whiptail --title "$TITLE" "$@" 3>&1 1>&2 2>&3; }
msg()     { ui --msgbox "$1" 14 72 || true; }
confirm() { ui --defaultno --yesno "$1" 14 72; }

# Liest einen Wert aus der .env (ohne die Datei auszuführen)
env_get() {
    [[ -f $ENV_FILE ]] || return 0
    sed -n "s/^$1='\(.*\)'\$/\1/p" "$ENV_FILE" | head -n1
}

# occ im Container als Nextcloud-Benutzer ausführen
occ() { docker exec -u abc nextcloud php /app/www/public/occ "$@"; }

compose() { docker compose --project-directory "$STACK_DIR" -f "$COMPOSE_FILE" "$@"; }

# ---------------------------------------------------------------- Voraussetzungen
check_system() {
    [[ $EUID -eq 0 ]] || die "Bitte mit sudo starten:  sudo bash $0"
    case "$(dpkg --print-architecture)" in
        arm64|amd64) ;;
        *) die "Es wird ein 64-Bit-System benötigt (Raspberry Pi OS 64 Bit)." ;;
    esac
    [[ -t 0 ]] || die "Das Skript braucht ein Terminal (z. B. deine SSH-Verbindung)."

    local missing=()
    command -v whiptail >/dev/null || missing+=(whiptail)
    command -v curl     >/dev/null || missing+=(curl)
    if ((${#missing[@]})); then
        info "Installiere fehlende Pakete: ${missing[*]}"
        apt-get update && apt-get install -y "${missing[@]}"
    fi
}

check_docker() {
    if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
        confirm "Docker bzw. Docker Compose fehlt.\n\nJetzt mit dem offiziellen Skript von get.docker.com installieren?" || abort
        info "Installiere Docker"
        local tmp
        tmp=$(mktemp)
        curl -fsSL https://get.docker.com -o "$tmp"
        sh "$tmp"
        rm -f "$tmp"
    fi
    systemctl enable --now docker >/dev/null 2>&1 || true
    docker info >/dev/null 2>&1 || die "Der Docker-Dienst läuft nicht."
}

check_port() {
    # Port 443 darf nur von einem bereits vorhandenen Nextcloud-Container belegt sein
    if ss -Hltn 'sport = :443' | grep -q . \
        && ! docker ps --format '{{.Names}}' | grep -qx nextcloud; then
        die "Port 443 ist bereits belegt (z. B. durch einen anderen Webserver)."
    fi
}

# ---------------------------------------------------------------- Eingaben
ask_data_dir() {
    local current dir probe fstype target
    current=$(env_get NEXTCLOUD_DATA)
    while true; do
        dir=$(ui --inputbox "Verzeichnis für die Nutzerdaten (HDD).\n\nEnter übernimmt die Vorgabe." \
                 12 72 "${current:-$DEFAULT_DATA_DIR}") || abort
        dir=${dir%/}

        if [[ $dir != /*/* ]]; then
            msg "Bitte einen vollständigen Pfad unterhalb eines Ordners angeben, z. B. $DEFAULT_DATA_DIR"
            continue
        fi
        if [[ $dir == *[\'\\:]* || $dir == *..* ]]; then
            msg "Der Pfad darf kein ' \\ : und kein .. enthalten."
            continue
        fi

        if [[ -n $current && $dir != "$current" && -n $(ls -A "$DB_DIR" 2>/dev/null) ]]; then
            confirm "Bisher lag das Datenverzeichnis in $current.\n\nDas Skript verschiebt KEINE Daten. Hast du sie selbst nach $dir verschoben?\n\nFortfahren?" || continue
        fi

        probe=$dir
        while [[ ! -e $probe ]]; do probe=$(dirname "$probe"); done
        fstype=$(findmnt -n -o FSTYPE -T "$probe")
        target=$(findmnt -n -o TARGET -T "$probe")

        case $fstype in
            vfat|exfat|ntfs|ntfs3|fuseblk)
                msg "Das Dateisystem ($fstype) unterstützt keine Linux-Rechte.\nDie HDD muss z. B. mit ext4 formatiert sein."
                continue ;;
        esac

        if [[ $target == "/" ]]; then
            confirm "ACHTUNG: $dir liegt auf dem Systemlaufwerk, nicht auf einer eigenen HDD.\n\nIst die HDD wirklich eingebunden?\n\nTrotzdem fortfahren?" || continue
        elif ! findmnt --fstab -n "$target" >/dev/null 2>&1; then
            confirm "$target steht nicht in /etc/fstab. Nach einem Neustart fehlt die HDD dann womöglich.\n\nTrotzdem fortfahren?" || continue
        fi
        break
    done
    DATA_DIR=$dir
}

ask_ip() {
    local detected
    detected=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p') || true
    [[ -n $detected ]] || detected=$(hostname -I | awk '{print $1}')
    while true; do
        SERVER_IP=$(ui --inputbox "IP-Adresse dieses Raspberry Pi.\n\nSie sollte fest sein (z. B. in der Fritzbox: 'immer die gleiche IPv4-Adresse zuweisen')." \
                       13 72 "$detected") || abort
        [[ $SERVER_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && break
        msg "Das ist keine gültige IPv4-Adresse."
    done
}

# Fragt ein Passwort zweimal ab. $1 = Bezeichnung
read_password() {
    local p1 p2
    while true; do
        p1=$(ui --passwordbox "$1\n\nMindestens 10 Zeichen, ohne ' und \\" 12 72) || return 1
        if ((${#p1} < 10)) || [[ $p1 == *[\'\\]* || $p1 == *[[:cntrl:]]* ]]; then
            msg "Mindestens 10 Zeichen, und bitte ohne ' und \\"
            continue
        fi
        p2=$(ui --passwordbox "$1\n\nZur Kontrolle wiederholen:" 12 72) || return 1
        if [[ $p1 != "$p2" ]]; then
            msg "Die Eingaben stimmen nicht überein."
            continue
        fi
        printf '%s' "$p1"
        return 0
    done
}

ask_username() {
    # $1 = Frage, $2 = Vorgabe
    local name
    while true; do
        name=$(ui --inputbox "$1" 11 72 "$2") || return 1
        if [[ -z $name || $name =~ ^[A-Za-z0-9_.@-]+$ ]]; then
            printf '%s' "$name"
            return 0
        fi
        msg "Erlaubt sind Buchstaben, Ziffern und _ . @ -"
    done
}

# 48 zufällige Zeichen (0-9, a-f)
random_password() { od -An -tx1 -N24 /dev/urandom | tr -d ' \n'; }

state() { if [[ -n $1 ]]; then echo "[gesetzt]"; else echo "[fehlt]"; fi; }

password_menu() {
    local choice value admin_locked=""

    # Datenbank und Redis tippt niemand von Hand: zufällig erzeugen, vorhandene behalten
    DB_PASS=$(env_get POSTGRES_PASSWORD)
    [[ -n $DB_PASS ]] || DB_PASS=$(random_password)
    REDIS_PASS=$(env_get REDIS_PASSWORD)
    [[ -n $REDIS_PASS ]] || REDIS_PASS=$(random_password)
    ADMIN_PASS=$(env_get NEXTCLOUD_ADMIN_PASSWORD)
    value=$(env_get NEXTCLOUD_ADMIN_USER); ADMIN_USER=${value:-admin}

    # Nach der Einrichtung ändert das Menü das Admin-Konto nicht mehr
    grep -qE "'installed' => true" "$CONFIG_DIR/www/nextcloud/config/config.php" 2>/dev/null \
        && [[ -n $ADMIN_PASS ]] && admin_locked=1

    while true; do
        choice=$(ui --ok-button "Auswählen" --cancel-button "Abbrechen" \
            --menu "Admin-Konto festlegen, dann 'Weiter' wählen." 14 74 3 \
            "1" "Admin-Benutzername      $ADMIN_USER" \
            "2" "Admin-Passwort          $(state "$ADMIN_PASS")" \
            "3" "Weiter") || abort

        case $choice in
            1|2) if [[ -n $admin_locked ]]; then
                   msg "Nextcloud ist schon eingerichtet. Das Admin-Konto änderst du in der Weboberfläche."
               elif [[ $choice == 1 ]]; then
                   value=$(ask_username "Name des Admin-Kontos (nur zur Verwaltung)" "$ADMIN_USER") \
                       && ADMIN_USER=${value:-admin}
               else
                   value=$(read_password "Passwort für den Nextcloud-Admin") && ADMIN_PASS=$value
               fi ;;
            3) if [[ -z $ADMIN_PASS ]]; then
                   msg "Das Admin-Passwort fehlt noch."
               else
                   break
               fi ;;
        esac
    done
}

# ---------------------------------------------------------------- Dateien
write_env() {
    info "Speichere Zugangsdaten in $ENV_FILE (nur für root lesbar)"
    install -d -m 750 "$STACK_DIR"
    (
        umask 077
        cat > "$ENV_FILE" <<EOF
PUID='$PUID_VALUE'
PGID='$PGID_VALUE'
NEXTCLOUD_DATA='$DATA_DIR'
POSTGRES_PASSWORD='$DB_PASS'
REDIS_PASSWORD='$REDIS_PASS'
NEXTCLOUD_ADMIN_USER='$ADMIN_USER'
NEXTCLOUD_ADMIN_PASSWORD='$ADMIN_PASS'
EOF
    )
    chown root:root "$ENV_FILE"
    chmod 600 "$ENV_FILE"
}

write_compose() {
    info "Schreibe $COMPOSE_FILE"
    if [[ -f $COMPOSE_FILE ]]; then
        local backup
        backup="$COMPOSE_FILE.bak-$(date +%Y%m%d-%H%M%S)"
        cp -p "$COMPOSE_FILE" "$backup"
        chmod 600 "$backup"
        warn "Vorhandene Datei gesichert als $backup"
    fi
    cat > "$COMPOSE_FILE" <<'EOF'
services:
  db:
    image: postgres:18-alpine
    container_name: db
    restart: unless-stopped
    volumes:
      - /var/lib/NextcloudDB:/var/lib/postgresql
    environment:
      - POSTGRES_PASSWORD=${POSTGRES_PASSWORD:?}
      - POSTGRES_USER=nextclouduser
      - POSTGRES_DB=nextclouddb
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U nextclouduser -d nextclouddb"]
      interval: 10s
      timeout: 5s
      retries: 12

  redis:
    image: redis:8-alpine
    container_name: redis
    restart: unless-stopped
    environment:
      - REDIS_PASSWORD=${REDIS_PASSWORD:?}
    command: ["sh", "-c", "exec docker-entrypoint.sh redis-server --requirepass \"$$REDIS_PASSWORD\""]
    healthcheck:
      test: ["CMD-SHELL", "REDISCLI_AUTH=\"$$REDIS_PASSWORD\" redis-cli ping | grep -q PONG"]
      interval: 10s
      timeout: 5s
      retries: 12

  nextcloud:
    image: lscr.io/linuxserver/nextcloud:latest
    container_name: nextcloud
    restart: unless-stopped
    volumes:
      - /var/lib/NextcloudConfig:/config
      - ${NEXTCLOUD_DATA:?}:/data
    environment:
      - PUID=${PUID:?}
      - PGID=${PGID:?}
      - TZ=Europe/Berlin
    ports:
      - "443:443"
    depends_on:
      db:
        condition: service_healthy
      redis:
        condition: service_healthy
EOF
    chmod 600 "$COMPOSE_FILE"
}

prepare_dirs() {
    install -d "$DB_DIR" "$CONFIG_DIR" "$DATA_DIR"
    chown "$PUID_VALUE:$PGID_VALUE" "$CONFIG_DIR" "$DATA_DIR"
    chmod 770 "$DATA_DIR"
}

# ---------------------------------------------------------------- Installation
wait_for_nextcloud() {
    info "Warte, bis Nextcloud antwortet (beim ersten Start einige Minuten)"
    local i
    for ((i = 0; i < 240; i++)); do
        if curl -ksf --max-time 10 https://127.0.0.1/status.php 2>/dev/null | grep -q '"installed"'; then
            echo
            return 0
        fi
        printf '.'
        sleep 5
    done
    echo
    die "Nextcloud antwortet nach 20 Minuten nicht. Prüfe: sudo docker logs nextcloud"
}

is_installed() { occ status --output=json 2>/dev/null | grep -q '"installed":true'; }

install_nextcloud() {
    if is_installed; then
        warn "Nextcloud ist bereits installiert. Vorhandene Konten und Passwörter bleiben unverändert."
        FRESH_INSTALL=""
        return 0
    fi
    info "Richte Nextcloud ein (statt Einrichtung im Browser)"
    # Passwörter werden als Umgebungsvariablen übergeben, nicht als Befehlszeile auf dem Host
    DBPASS=$DB_PASS ADMINPASS=$ADMIN_PASS \
    docker exec -u abc -e DBPASS -e ADMINPASS nextcloud sh -c '
        php /app/www/public/occ maintenance:install \
            --database pgsql --database-host db \
            --database-name nextclouddb --database-user nextclouduser \
            --database-pass "$DBPASS" \
            --admin-user "$1" --admin-pass "$ADMINPASS" \
            --data-dir /data' sh "$ADMIN_USER"
    FRESH_INSTALL=1
}

json_escape() {
    local s=${1//\\/\\\\}
    printf '%s' "${s//\"/\\\"}"
}

apply_config() {
    info "Schreibe die Einstellungen in die config.php (Redis, Vorschauen, Region ...)"
    # Über 'occ config:import' statt Handarbeit mit nano
    docker exec -i -u abc nextcloud php /app/www/public/occ config:import <<EOF
{
  "system": {
    "default_phone_region": "DE",
    "enable_previews": true,
    "enabledPreviewProviders": [
      "OC\\\\Preview\\\\PNG",
      "OC\\\\Preview\\\\JPEG",
      "OC\\\\Preview\\\\GIF",
      "OC\\\\Preview\\\\BMP",
      "OC\\\\Preview\\\\XBitmap",
      "OC\\\\Preview\\\\MP3",
      "OC\\\\Preview\\\\TXT",
      "OC\\\\Preview\\\\MarkDown",
      "OC\\\\Preview\\\\OpenDocument",
      "OC\\\\Preview\\\\Krita",
      "OC\\\\Preview\\\\HEIC"
    ],
    "maintenance_window_start": 1,
    "memcache.local": "\\\\OC\\\\Memcache\\\\APCu",
    "memcache.distributed": "\\\\OC\\\\Memcache\\\\Redis",
    "memcache.locking": "\\\\OC\\\\Memcache\\\\Redis",
    "redis": {
      "host": "redis",
      "password": "$(json_escape "$REDIS_PASS")",
      "port": 6379
    },
    "overwrite.cli.url": "https://$SERVER_IP"
  }
}
EOF
}

add_trusted_domain() {
    local domain=$1 list index=0
    list=$(occ config:system:get trusted_domains)
    grep -qxF "$domain" <<<"$list" && return 0
    # ersten freien Platz suchen, damit eigene Einträge erhalten bleiben
    while ((index < 50)) && occ config:system:get trusted_domains "$index" >/dev/null 2>&1; do
        index=$((index + 1))
    done
    occ config:system:set trusted_domains "$index" --value="$domain"
}

set_hsts() {
    local conf="$CONFIG_DIR/nginx/site-confs/default.conf"
    info "Ergänze den HSTS-Header in nginx"
    if [[ ! -f $conf ]]; then
        warn "$conf nicht gefunden, HSTS übersprungen."
    elif grep -qE '^[[:space:]]*add_header[[:space:]]+Strict-Transport-Security' "$conf"; then
        echo "Bereits vorhanden."
    elif grep -qE '^[[:space:]]*add_header[[:space:]]+X-XSS-Protection' "$conf"; then
        sed -i '/^[[:space:]]*add_header[[:space:]]\+X-XSS-Protection/a\    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;' "$conf"
    else
        warn "Passende Stelle in $conf nicht gefunden, HSTS bitte von Hand ergänzen."
    fi
}

maintenance() {
    info "Führe die Wartungsbefehle aus"
    occ db:add-missing-indices
    occ maintenance:repair --include-expensive
    occ app:disable app_api || warn "AppAPI war nicht aktiv."
    # Hintergrundjobs über den Cron im Container (läuft alle 5 Minuten)
    occ background:cron
}

# Startet die Hintergrundjobs sofort, statt auf den ersten 5-Minuten-Takt zu warten
run_cron() {
    info "Starte Cron zweimal (kann ein paar Minuten dauern)"
    CRON_OK=""
    # Der zweite Lauf erledigt Aufgaben, die beim ersten noch offen waren
    if occ_cron && occ_cron && [[ -n $(occ config:app:get core lastcron 2>/dev/null) ]]; then
        CRON_OK=1
        echo "Cron ist gelaufen."
    else
        warn "Cron ließ sich nicht bestätigen. Das Protokoll bleibt deshalb unverändert."
    fi
}

occ_cron() { docker exec -u abc nextcloud php -f /app/www/public/cron.php; }

# Meldungen aus der Einrichtung leeren, vorher eine Kopie sichern
clear_log() {
    local log="$DATA_DIR/nextcloud.log"
    [[ -n $FRESH_INSTALL && -n $CRON_OK && -s $log ]] || return 0
    cp -p "$log" "$log.installation"
    truncate -s 0 "$log"
    echo "Meldungen aus der Einrichtung geleert, Kopie: $log.installation"
}

# ---------------------------------------------------------------- Ablauf
main() {
    check_system
    check_docker
    check_port

    # Besitzer der Dateien: der Benutzer, der sudo aufgerufen hat (sonst 1000)
    PUID_VALUE=${SUDO_UID:-1000}
    PGID_VALUE=${SUDO_GID:-1000}
    if [[ $PUID_VALUE == 0 ]]; then PUID_VALUE=1000 PGID_VALUE=1000; fi
    local old
    old=$(env_get PUID); PUID_VALUE=${old:-$PUID_VALUE}
    old=$(env_get PGID); PGID_VALUE=${old:-$PGID_VALUE}

    if [[ -n $(ls -A "$DB_DIR" 2>/dev/null) && -z $(env_get POSTGRES_PASSWORD) ]]; then
        die "In $DB_DIR liegt schon eine Datenbank, aber es gibt keine $ENV_FILE dazu (frühere Installation von Hand?). Das Skript rührt sie nicht an."
    fi

    ask_data_dir
    ask_ip
    password_menu

    confirm "Jetzt installieren?\n\nNutzerdaten:  $DATA_DIR\nIP-Adresse:   $SERVER_IP\nAdmin:        $ADMIN_USER" || abort

    write_env
    write_compose
    prepare_dirs

    info "Lade die Images und starte die Container"
    compose up -d
    wait_for_nextcloud

    install_nextcloud
    apply_config
    add_trusted_domain "$SERVER_IP"
    add_trusted_domain "$(hostname).local"
    set_hsts
    maintenance

    info "Starte die Container neu"
    compose down
    compose up -d
    wait_for_nextcloud
    is_installed || die "Nextcloud meldet sich nicht als installiert."

    run_cron
    clear_log

    printf '\n\033[1;32m============================================================\033[0m\n'
    printf '  Fertig! Diese Adresse in den Browser kopieren:\n\n'
    printf '      https://%s\n\n' "$SERVER_IP"
    printf '  Alternativ im Heimnetz:  https://%s.local\n\n' "$(hostname)"
    printf '  Admin-Konto:  %s\n' "$ADMIN_USER"
    printf '  Passwörter:   sudo cat %s\n\n' "$ENV_FILE"
    printf '  Nächster Schritt: als Admin anmelden und unter "Konten"\n'
    printf '  einen Benutzer für den Alltag anlegen.\n\n'
    printf '  Die Zertifikatswarnung im Browser ist normal\n'
    printf '  (selbst signiertes Zertifikat).\n'
    printf '\033[1;32m============================================================\033[0m\n'
}

main "$@"

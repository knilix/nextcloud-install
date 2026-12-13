#!/usr/bin/env bash
# =============================================================================
#  Nextcloud Teil 2: Zugriff von außen über eine Domain
#
#  Voraussetzung: Installation aus Teil 1 (nextcloud-install.sh) und ein
#  eingerichteter Nginx Proxy Manager (NPM) auf einem ANDEREN Gerät.
#
#  Aufruf:        sudo bash nextcloud-extern.sh
#  Rückgängig:    sudo bash nextcloud-extern.sh --undo
#
#  Maintainer: knilix (https://github.com/knilix)
# =============================================================================
set -Eeuo pipefail

readonly STACK_DIR="/opt/dockervolumes/nextcloud"
readonly CONFIG_PHP="/var/lib/NextcloudConfig/www/nextcloud/config/config.php"
readonly NGINX_DIR="/var/lib/NextcloudConfig/nginx"
readonly STATE_FILE="$STACK_DIR/extern.state"
readonly NPM_FILE="$STACK_DIR/npm-advanced.conf"
readonly TITLE="Nextcloud: Zugriff von außen"

PROXY_IP="" DOMAIN="" PI_IP=""

info()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mHinweis:\033[0m %s\n' "$*"; }
die()   { printf '\n\033[1;31mFehler:\033[0m %s\n' "$*" >&2; exit 1; }
abort() { die "Abgebrochen. Es wurde nichts verändert."; }

trap 'die "Schritt in Zeile $LINENO fehlgeschlagen. Die Meldung darüber zeigt die Ursache."' ERR

ui()      { whiptail --title "$TITLE" "$@" 3>&1 1>&2 2>&3; }
msg()     { ui --msgbox "$1" 12 72 || true; }
confirm() { ui --defaultno --yesno "$1" 14 72; }

occ() { docker exec -u abc nextcloud php /app/www/public/occ "$@"; }

# Einzelwert lesen (leer, wenn nicht gesetzt)
cfg_get() { occ config:system:get "$@" 2>/dev/null || true; }

# Gibt die Position eines Eintrags in einer Liste aus. $1 = Liste, $2 = Wert
list_index() {
    local i
    for ((i = 0; i < 50; i++)); do
        if [[ $(cfg_get "$1" "$i") == "$2" ]]; then
            echo "$i"
            return 0
        fi
    done
    return 1
}

# Ergänzt einen Eintrag, ohne vorhandene zu überschreiben
list_add() {
    local i
    list_index "$1" "$2" >/dev/null && return 0
    for ((i = 0; i < 50; i++)); do
        if [[ -z $(cfg_get "$1" "$i") ]]; then
            occ config:system:set "$1" "$i" --value="$2"
            return 0
        fi
    done
    die "In $1 ist kein Platz mehr frei."
}

list_remove() {
    local i
    if i=$(list_index "$1" "$2"); then
        occ config:system:delete "$1" "$i"
    fi
}

state_get() {
    [[ -f $STATE_FILE ]] || return 0
    sed -n "s/^$1=//p" "$STATE_FILE" | head -n1
}

# Setzt einen Wert wieder auf den früheren Stand
restore() {
    if [[ -n $2 ]]; then
        occ config:system:set "$1" --value="$2"
    else
        occ config:system:delete "$1"
    fi
}

valid_ip() {
    local part
    [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    for part in ${1//./ }; do
        ((10#$part <= 255)) || return 1
    done
}

check_system() {
    [[ $EUID -eq 0 ]] || die "Bitte mit sudo starten:  sudo bash $0"
    [[ -t 0 ]] || die "Das Skript braucht ein Terminal (z. B. deine SSH-Verbindung)."
    command -v whiptail >/dev/null || die "whiptail fehlt:  sudo apt install whiptail"
    command -v docker >/dev/null || die "Docker fehlt. Bitte zuerst Teil 1 ausführen."
    docker ps --format '{{.Names}}' | grep -qx nextcloud \
        || die "Der Container 'nextcloud' läuft nicht. Bitte zuerst Teil 1 ausführen."
    occ status --output=json 2>/dev/null | grep -q '"installed":true' \
        || die "Nextcloud ist nicht eingerichtet oder antwortet nicht."
}

backup_config() {
    local backup
    [[ -f $CONFIG_PHP ]] || die "$CONFIG_PHP nicht gefunden."
    backup="$CONFIG_PHP.bak-extern-$(date +%Y%m%d-%H%M%S)"
    cp -p "$CONFIG_PHP" "$backup"
    chmod 600 "$backup"
    echo "Sicherung: $backup"
}

ask_values() {
    local old_proxy old_domain detected
    detected=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p') || true
    PI_IP=${detected:-$(hostname -I | awk '{print $1}')}

    old_proxy=$(state_get PROXY_IP)
    old_domain=$(state_get DOMAIN)

    while true; do
        PROXY_IP=$(ui --inputbox "IP-Adresse des Geräts, auf dem der Nginx Proxy Manager läuft." \
                      11 72 "$old_proxy") || abort
        if ! valid_ip "$PROXY_IP"; then
            msg "Das ist keine gültige IPv4-Adresse."
        elif [[ $PROXY_IP == "$PI_IP" ]]; then
            msg "Das ist die Adresse dieses Pi. Der Proxy muss auf einem anderen Gerät laufen."
        else
            break
        fi
    done

    while true; do
        DOMAIN=$(ui --inputbox "Domain für Nextcloud, z. B. cloud.example.de" \
                    11 72 "$old_domain") || abort
        DOMAIN=${DOMAIN,,}
        DOMAIN=${DOMAIN#http://}
        DOMAIN=${DOMAIN#https://}
        DOMAIN=${DOMAIN%/}
        [[ $DOMAIN =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]([a-z0-9-]*[a-z0-9])$ ]] && break
        msg "Bitte nur den Domainnamen eingeben, ohne Port und Pfad.\n(Umlaut-Domains in der Schreibweise xn--...)"
    done

    confirm "So übernehmen?\n\nProxy-IP:  $PROXY_IP\nDomain:    $DOMAIN" || abort
}

# Merkt sich den Stand vor der ersten Änderung, damit --undo möglich ist
save_state() {
    local prev_url prev_proto added_domain added_proxy old_domain old_proxy

    if [[ -f $STATE_FILE ]]; then
        prev_url=$(state_get PREV_URL)
        prev_proto=$(state_get PREV_PROTO)
        old_domain=$(state_get DOMAIN)
        old_proxy=$(state_get PROXY_IP)
        # Bei neuer Domain oder neuer Proxy-IP den alten Eintrag entfernen
        if [[ $old_domain != "$DOMAIN" && $(state_get ADDED_DOMAIN) == 1 ]]; then
            list_remove trusted_domains "$old_domain"
        fi
        if [[ $old_proxy != "$PROXY_IP" && $(state_get ADDED_PROXY) == 1 ]]; then
            list_remove trusted_proxies "$old_proxy"
        fi
    else
        prev_url=$(cfg_get overwrite.cli.url)
        prev_proto=$(cfg_get overwriteprotocol)
        old_domain="" old_proxy=""
    fi

    # Nur Einträge, die dieses Skript angelegt hat, darf --undo wieder entfernen
    added_domain=1 added_proxy=1
    if [[ $old_domain == "$DOMAIN" ]]; then
        added_domain=$(state_get ADDED_DOMAIN)
    elif list_index trusted_domains "$DOMAIN" >/dev/null; then
        added_domain=0
    fi
    if [[ $old_proxy == "$PROXY_IP" ]]; then
        added_proxy=$(state_get ADDED_PROXY)
    elif list_index trusted_proxies "$PROXY_IP" >/dev/null; then
        added_proxy=0
    fi

    cat > "$STATE_FILE" <<EOF
DOMAIN=$DOMAIN
PROXY_IP=$PROXY_IP
ADDED_DOMAIN=$added_domain
ADDED_PROXY=$added_proxy
PREV_URL=$prev_url
PREV_PROTO=$prev_proto
EOF
    chmod 600 "$STATE_FILE"
}

apply_config() {
    info "Passe die Nextcloud-Einstellungen an"
    list_add trusted_domains "$DOMAIN"
    list_add trusted_proxies "$PROXY_IP"
    occ config:system:set overwriteprotocol --value=https
    occ config:system:set overwrite.cli.url --value="https://$DOMAIN"
    # 'overwritehost' bleibt bewusst leer: so geht der Zugriff über die IP weiter
}

# Das Image sendet HSTS selbst. Die Zeile aus Teil 1 wäre ein zweiter Header,
# das verschlechtert die Bewertung bei SSL Labs.
fix_hsts() {
    local conf="$NGINX_DIR/site-confs/default.conf"
    local ssl="$NGINX_DIR/ssl.conf"
    local pattern='^[[:space:]]*add_header[[:space:]]+Strict-Transport-Security'
    [[ -f $conf && -f $ssl ]] || return 0
    grep -qE "$pattern" "$ssl" && grep -qE "$pattern" "$conf" || return 0
    info "Entferne den doppelten HSTS-Header und starte Nextcloud neu"
    sed -i -E "/$pattern/d" "$conf"
    docker restart nextcloud >/dev/null
}

write_npm_file() {
    cat > "$NPM_FILE" <<'EOF'
# Nextcloud WebDAV / CalDAV Redirects
location = /.well-known/carddav {
    return 301 $scheme://$host/remote.php/dav;
}
location = /.well-known/caldav {
    return 301 $scheme://$host/remote.php/dav;
}
location = /.well-known/webfinger {
    return 301 $scheme://$host/index.php/.well-known/webfinger;
}
location = /.well-known/nodeinfo {
    return 301 $scheme://$host/index.php/.well-known/nodeinfo;
}

# Upload & Timeout Tuning
client_max_body_size 100G;
client_body_timeout 3600s;
proxy_read_timeout 3600s;
proxy_send_timeout 3600s;

# Direktes Streaming zum Backend
proxy_buffering off;
proxy_request_buffering off;

# Verhindert Verbindungsabbrueche auf Apple-Geraeten
proxy_hide_header Upgrade;
EOF
}

show_result() {
    printf '\n\033[1;32m============================================================\033[0m\n'
    printf '  Nextcloud ist vorbereitet. Jetzt im Nginx Proxy Manager\n'
    printf '  unter "Proxy Hosts" diesen Eintrag anlegen:\n\n'
    printf '  Reiter "Details"\n'
    printf '    Domain Names:          %s\n' "$DOMAIN"
    printf '    Scheme:                https\n'
    printf '    Forward Hostname / IP: %s\n' "$PI_IP"
    printf '    Forward Port:          443\n'
    printf '    Block Common Exploits: an (bei Fehler 403 abschalten)\n'
    printf '    Websockets Support:    an\n\n'
    printf '  Reiter "SSL"\n'
    printf '    Neues Zertifikat von Let'\''s Encrypt anfordern\n'
    printf '    Force SSL:             an\n'
    printf '    HTTP/2 Support:        an\n'
    printf '    HSTS:                  aus (sendet Nextcloud selbst)\n\n'
    printf '  Feld "Custom Nginx Configuration" (Reiter "Advanced"\n'
    printf '  bzw. Zahnrad) - alles zwischen den Linien kopieren:\n'
    printf -- '------------------------------------------------------------\n'
    cat "$NPM_FILE"
    printf -- '------------------------------------------------------------\n\n'
    printf '  Danach im Browser:  https://%s\n' "$DOMAIN"
    printf '  Test am besten über Mobilfunk (WLAN aus).\n\n'
    printf '  Den NPM-Block noch einmal anzeigen:\n'
    printf '    sudo cat %s\n' "$NPM_FILE"
    printf '\033[1;32m============================================================\033[0m\n'
}

undo() {
    [[ -f $STATE_FILE ]] || die "Es gibt nichts zurückzunehmen ($STATE_FILE fehlt)."
    confirm "Zugriff über $(state_get DOMAIN) zurücknehmen?" || abort
    backup_config
    info "Setze die Einstellungen zurück"
    [[ $(state_get ADDED_DOMAIN) != 1 ]] || list_remove trusted_domains "$(state_get DOMAIN)"
    [[ $(state_get ADDED_PROXY) != 1 ]] || list_remove trusted_proxies "$(state_get PROXY_IP)"
    restore overwriteprotocol "$(state_get PREV_PROTO)"
    restore overwrite.cli.url "$(state_get PREV_URL)"
    rm -f "$STATE_FILE" "$NPM_FILE"
    echo
    echo "Erledigt. Entferne auch den Proxy Host im NPM und die Portfreigabe im Router,"
    echo "falls du sie nicht anderweitig brauchst."
}

main() {
    case ${1:-} in
        ""|--undo) ;;
        *) die "Unbekannte Option: $1  (erlaubt: --undo)" ;;
    esac
    check_system

    if [[ ${1:-} == --undo ]]; then
        undo
        return 0
    fi

    ask_values
    info "Sichere die config.php"
    backup_config
    save_state
    apply_config
    fix_hsts
    write_npm_file
    show_result
}

main "$@"

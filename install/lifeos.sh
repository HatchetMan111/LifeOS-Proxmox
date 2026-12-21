#!/usr/bin/env bash
# =============================================================================
#  LifeOS (Edi Life OS) – Proxmox VE One-Liner Installer (Community-Scripts-Stil)
#  Upstream: https://github.com/edrisranjbar/lifeos  (MIT)
#  Repo:     https://github.com/HatchetMan111/LifeOS-Proxmox
#
#  Erstellt einen unprivilegierten LXC-Container und installiert darin
#  LifeOS v2 (Laravel 13 + Vue, PHP 8.4) nativ mit Apache 2, MariaDB und
#  dem offiziellen Release-ZIP (Composer-Dependencies + gebaute Assets
#  enthalten, SHA-256-geprüft). Kein Docker, kein Node/Composer-Build.
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " -- --id 150 --port 8080 --user admin
#
#  Update / Status / Uninstall / Debug:
#    ... " -- --update [--id 150] | --status [--id 150] | --uninstall --id 150 | --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
APP_TITLE="LifeOS (Edi Life OS)"
UPSTREAM_OWNER="edrisranjbar"
UPSTREAM_REPO="lifeos"
UPSTREAM_REPO_URL="https://github.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}"
UPSTREAM_FALLBACK_VERSION="v2.0.0"      # Fallback, falls GitHub-API nicht erreichbar
REPO_OWNER="HatchetMan111"
REPO_NAME="LifeOS-Proxmox"
REPO_REF="main"
ONE_LINER="bash -c \"\$(wget -qLO - https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_REF}/install/lifeos.sh)\""

CT_ID="${LIFEOS_CT_ID:-${CTID:-}}"
CT_HOSTNAME="${LIFEOS_HOSTNAME:-lifeos}"
CT_STORAGE="${LIFEOS_STORAGE:-${STORAGE:-}}"
CT_DISK="${LIFEOS_DISK:-${DISK:-8}}"          # GB (min. 6)
CT_CORES="${LIFEOS_CORES:-${CPU:-2}}"
CT_MEMORY="${LIFEOS_MEMORY:-${RAM:-2048}}"    # MB
CT_SWAP="${LIFEOS_SWAP:-1024}"
CT_BRIDGE="${LIFEOS_BRIDGE:-vmbr0}"
CT_IP="${LIFEOS_IP:-${STATIC_IP:-dhcp}}"
CT_GATEWAY="${LIFEOS_GATEWAY:-${GATEWAY:-}}"
CT_PASSWORD="${LIFEOS_ROOT_PASSWORD:-${CT_PASSWORD:-}}"

APP_DIR="/opt/lifeos"
PORT="${LIFEOS_PORT:-8080}"
PORT_GIVEN=false
[[ -n "${LIFEOS_PORT:-}" ]] && PORT_GIVEN=true
ADMIN_USER="${LIFEOS_USER:-admin}"
ADMIN_PASSWORD="${LIFEOS_PASSWORD:-}"
DB_NAME="${LIFEOS_DB_NAME:-lifeos}"
DB_USER="${LIFEOS_DB_USER:-lifeos}"
DB_PASSWORD="${LIFEOS_DB_PASSWORD:-}"
API_TOKEN="${LIFEOS_API_TOKEN:-}"
TIMEZONE="${LIFEOS_TIMEZONE:-Europe/Berlin}"
UPSTREAM_VERSION="${LIFEOS_VERSION:-}"

MODE="install"                       # install | update | status | uninstall
ASSUME_YES=false
FORCE=false
CURRENT_STAGE="Initialisierung"
TEMPLATE_VOLID=""
CT_IP_ADDR=""
TMP_DIR=""
RELEASE_TAG=""
ZIP_FILE=""
ZIP_SHA=""

# ── Farben & Logging ───────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; BOLD=""; NC=""
fi
info()  { echo -e "${BLUE}ℹ${NC}  $*"; }
ok()    { echo -e "${GREEN}✔${NC}  $*"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $*"; }
err()   { echo -e "${RED}✘${NC}  $*" >&2; }
die()   { err "$*"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $* ━━━${NC}"; }

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR" || true
  fi
}
trap cleanup EXIT

# Vollständige Fehlerkette statt nur der letzten Zeile.
on_error() {
  local ec=$1 line=$2 cmd=$3
  set +e
  {
    echo
    echo -e "${RED}${BOLD}████████  INSTALLATION FEHLGESCHLAGEN  ████████${NC}"
    echo "Exit-Code : ${ec}"
    echo "Zeile     : ${line}"
    echo "Befehl    : ${cmd}"
    echo "Phase     : ${CURRENT_STAGE}"
    echo "Modus     : ${MODE}"
    echo "CTID      : ${CT_ID:-<noch nicht gesetzt>}"
    echo "───────────────────────────────────────────────"
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
      echo "--- systemctl status (apache2, mariadb, lifeos) ---"
      pct exec "$CT_ID" -- systemctl status apache2 mariadb lifeos --no-pager -l 2>&1 | tail -n 30
      echo "--- journalctl (letzte 40 Zeilen) ---"
      pct exec "$CT_ID" -- journalctl -u apache2 -u mariadb -u lifeos -n 40 --no-pager 2>&1 | tail -n 40
      echo "--- Apache/Setup-Logs ---"
      pct exec "$CT_ID" -- bash -c \
        'tail -n 40 /var/log/apache2/lifeos-error.log 2>/dev/null; tail -n 40 /var/log/lifeos-setup.log 2>/dev/null; find /opt/lifeos/laravel/storage/logs -maxdepth 1 -type f -exec tail -n 30 {} + 2>/dev/null' 2>&1 | tail -n 80
    fi
    echo "───────────────────────────────────────────────"
    echo "Voller Trace: ${ONE_LINER} -- --debug"
    echo -e "${RED}█████████████████████████████████████████████${NC}"
  } >&2
  exit "$ec"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

# ── Hilfe ───────────────────────────────────────────────────────────────────
print_help() {
  cat <<'EOF'
LifeOS (Edi Life OS) – Proxmox-Installer (Laravel 13 + Apache + PHP 8.4 + MariaDB, LXC)

Installation:  bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)"

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " -- --id 150):
  --id ID, --ctid ID   Container-ID (Default: nächste freie ID via pvesh)
  --hostname NAME      Container-Hostname (Default: lifeos)
  --storage NAME       Storage für rootfs (Default: automatisch – Thin-Pool mit Reserve vor dir)
  --disk GB, --rootfs GB  Disk-Größe (Default: 8, min. 6)
  --cores N            vCPUs (Default: 2)
  --memory MB          RAM (Default: 2048)
  --swap MB            Swap (Default: 1024)
  --bridge BR          Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR            Statt DHCP, z. B. 10.120.1.50/24 (+ --gateway 10.120.1.1)
  --gateway GW         Gateway für statische IP
  --root-password PW   Root-Passwort des Containers (Default: generiert)
  --port PORT          Web-Port in Apache (Default: 8080)
  --user NAME          LifeOS-Anmeldename (Default: admin)
  --app-password PW    LifeOS-Passwort (Default: generiert)
  --db-name NAME       Datenbankname (Default: lifeos)
  --db-user NAME       Datenbankbenutzer (Default: lifeos)
  --db-password PW     Datenbankpasswort (Default: generiert)
  --api-token TOKEN    Bearer-Token für API/MCP aktivieren ("auto" = generieren; Default: aus)
  --timezone TZ        Zeitzone (Default: Europe/Berlin)
  --version TAG        Upstream-Release (Default: neuestes Release, z. B. v2.0.0)
  --yes / -y / --non-interactive  Rückfragen überspringen
  --update             LifeOS im bestehenden Container auf das Release aktualisieren
                       (config.php, Daten und Anhänge bleiben erhalten; CT per ID/Hostname)
  --status             Status, URL, Version und Zugangsdaten anzeigen
  --uninstall          Container stoppen und löschen (fragt nach, außer --yes)
  --force              Vorhandenen lifeos-Container ersetzen (Datenverlust!)
  --debug              Vollständiges bash -x-Trace

Env-Variablen für Automatisierung (mit --non-interactive):
  CTID, CPU/CORES, RAM, DISK, STORAGE, STATIC_IP, GATEWAY, CT_PASSWORD,
  LIFEOS_PORT, LIFEOS_USER, LIFEOS_PASSWORD, LIFEOS_DB_PASSWORD,
  LIFEOS_API_TOKEN, LIFEOS_TIMEZONE, LIFEOS_VERSION

Modus:  Install (Default) / --update / --status / --uninstall
EOF
}

# ── Validierung ─────────────────────────────────────────────────────────────
valid_ipv4() {
  local ip="$1" o
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r -a o <<< "$ip"
  local n
  for n in "${o[@]}"; do
    ((10#$n <= 255)) || return 1
  done
  return 0
}

valid_cidr() {
  local cidr="$1" ip pr
  [[ "$cidr" == */* ]] || return 1
  ip="${cidr%/*}"; pr="${cidr#*/}"
  valid_ipv4 "$ip" || return 1
  [[ "$pr" =~ ^[0-9]+$ ]] || return 1
  ((pr >= 0 && pr <= 32))
}

valid_hostname() {
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]
}

parse_args() {
  local args=("$@")
  # `bash -c "SCRIPT" -- --update` setzt $0="--" und übergibt Optionen in $@;
  # `bash -c "SCRIPT" --update` setzt $0="--update" direkt. Beides abfangen.
  if [[ "$0" == -* && "$0" != "--" && "$0" != "-s" ]]; then
    args=("$0" "${args[@]}")
  fi
  if [[ ${#args[@]} -gt 0 && "${args[0]}" == "--" ]]; then
    args=("${args[@]:1}")
  fi

  local i=0 n=${#args[@]} opt val
  while [[ $i -lt $n ]]; do
    opt="${args[$i]}"
    case "$opt" in
      --id|--ctid|--hostname|--storage|--rootfs|--disk|--cores|--memory|--swap|--bridge|--ip|--gateway|--root-password|--port|--user|--app-password|--db-name|--db-user|--db-password|--api-token|--timezone|--version)
        if [[ $((i + 1)) -ge $n ]]; then
          die "Option $opt braucht einen Wert (--help zeigt alle Optionen)."
        fi
        val="${args[$((i + 1))]}"
        i=$((i + 2))
        case "$opt" in
          --id|--ctid)     CT_ID="$val" ;;
          --hostname)      CT_HOSTNAME="$val" ;;
          --storage)       CT_STORAGE="$val" ;;
          --rootfs|--disk) CT_DISK="$val" ;;
          --cores)         CT_CORES="$val" ;;
          --memory)        CT_MEMORY="$val" ;;
          --swap)          CT_SWAP="$val" ;;
          --bridge)        CT_BRIDGE="$val" ;;
          --ip)            CT_IP="$val" ;;
          --gateway)       CT_GATEWAY="$val" ;;
          --root-password) CT_PASSWORD="$val" ;;
          --port)          PORT="$val"; PORT_GIVEN=true ;;
          --user)          ADMIN_USER="$val" ;;
          --app-password)  ADMIN_PASSWORD="$val" ;;
          --db-name)       DB_NAME="$val" ;;
          --db-user)       DB_USER="$val" ;;
          --db-password)   DB_PASSWORD="$val" ;;
          --api-token)     API_TOKEN="$val" ;;
          --timezone)      TIMEZONE="$val" ;;
          --version)       UPSTREAM_VERSION="$val" ;;
        esac
        ;;
      --yes|-y|--non-interactive) ASSUME_YES=true; i=$((i + 1)) ;;
      --update)          MODE="update"; i=$((i + 1)) ;;
      --status)          MODE="status"; i=$((i + 1)) ;;
      --uninstall)       MODE="uninstall"; i=$((i + 1)) ;;
      --force)           FORCE=true; i=$((i + 1)) ;;
      --debug|-x)        set -x; i=$((i + 1)) ;;
      --help|-h)         print_help; exit 0 ;;
      *)                 die "Unbekannte Option: ${args[$i]} (--help zeigt alle Optionen)" ;;
    esac
  done

  validate_config
}

validate_config() {
  if ! [[ "$PORT" =~ ^[0-9]+$ ]] || ((PORT < 1 || PORT > 65535)); then
    die "Ungültiger Port: '$PORT' (1–65535 erwartet, z. B. --port 8080)"
  fi
  if ! [[ "$CT_CORES" =~ ^[0-9]+$ ]] || ((CT_CORES < 1 || CT_CORES > 64)); then
    die "Ungültige Core-Anzahl: '$CT_CORES' (1–64 erwartet)"
  fi
  if ! [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] || ((CT_MEMORY < 512)); then
    die "Ungültiger RAM-Wert: '$CT_MEMORY' (MB, mindestens 512)"
  fi
  if ! [[ "$CT_SWAP" =~ ^[0-9]+$ ]]; then
    die "Ungültiger Swap-Wert: '$CT_SWAP' (MB, 0 erlaubt)"
  fi
  if ! [[ "$CT_DISK" =~ ^[0-9]+$ ]] || ((CT_DISK < 6)); then
    die "Ungültige Disk-Größe: '$CT_DISK' (GB, mindestens 6 – Debian + PHP + MariaDB + LifeOS)"
  fi
  if ! valid_hostname "$CT_HOSTNAME"; then
    die "Ungültiger Hostname: '$CT_HOSTNAME' (lowercase a-z, 0-9, '-')"
  fi
  if [[ -n "$CT_ID" ]]; then
    if ! [[ "$CT_ID" =~ ^[0-9]+$ ]] || ((CT_ID < 100)); then
      die "Ungültige CT-ID: '$CT_ID' (numerisch, ≥ 100)"
    fi
  fi
  if [[ "$CT_IP" != "dhcp" ]] && ! valid_cidr "$CT_IP"; then
    die "Ungültige IP: '$CT_IP' (dhcp oder CIDR wie 10.120.1.50/24 erwartet)"
  fi
  if [[ -n "$CT_GATEWAY" ]] && ! valid_ipv4 "$CT_GATEWAY"; then
    die "Ungültiges Gateway: '$CT_GATEWAY' (IPv4 wie 10.120.1.1 erwartet)"
  fi
  if [[ -n "$CT_GATEWAY" && "$CT_IP" == "dhcp" ]]; then
    die "--gateway geht nur zusammen mit einer statischen --ip (z. B. --ip 10.120.1.50/24)."
  fi
  if ! [[ "$ADMIN_USER" =~ ^[A-Za-z0-9._@+-]{1,64}$ ]]; then
    die "Ungültiger LifeOS-Benutzer: '$ADMIN_USER' (a-z, A-Z, 0-9, . _ @ + -; max. 64 Zeichen)"
  fi
  if [[ -n "$ADMIN_PASSWORD" ]] && ! [[ "$ADMIN_PASSWORD" =~ ^[A-Za-z0-9._@#%+=!-]{6,128}$ ]]; then
    die "Ungültiges LifeOS-Passwort (6–128 Zeichen: A-Z a-z 0-9 . _ @ # % + = ! -)."
  fi
  if ! [[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]]; then
    die "Ungültiger DB-Name: '$DB_NAME' (a-z, A-Z, 0-9, _; max. 64 Zeichen)"
  fi
  if ! [[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]]; then
    die "Ungültiger DB-Benutzer: '$DB_USER' (a-z, A-Z, 0-9, _; max. 32 Zeichen)"
  fi
  if [[ -n "$DB_PASSWORD" ]] && ! [[ "$DB_PASSWORD" =~ ^[A-Za-z0-9._@#%+=-]{8,128}$ ]]; then
    die "Ungültiges DB-Passwort (8–128 Zeichen: A-Z a-z 0-9 . _ @ # % + = -)."
  fi
  if [[ -n "$API_TOKEN" && "$API_TOKEN" != "auto" ]] && ! [[ "$API_TOKEN" =~ ^[A-Za-z0-9._-]{16,128}$ ]]; then
    die "Ungültiger API-Token (16–128 Zeichen: A-Z a-z 0-9 . _ -) oder --api-token auto."
  fi
  if ! [[ "$TIMEZONE" =~ ^[A-Za-z0-9_/+.-]{2,64}$ ]]; then
    die "Ungültige Zeitzone: '$TIMEZONE' (z. B. Europe/Berlin)"
  fi
  if [[ -n "$UPSTREAM_VERSION" ]] && ! [[ "$UPSTREAM_VERSION" =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then
    die "Ungültige Upstream-Version: '$UPSTREAM_VERSION' (z. B. v2.0.0)"
  fi
  if [[ -n "$CT_PASSWORD" ]]; then
    if [[ "$CT_PASSWORD" =~ [[:space:]] ]] || ((${#CT_PASSWORD} < 4 || ${#CT_PASSWORD} > 128)); then
      die "Ungültiges Root-Passwort (4–128 Zeichen, keine Leerzeichen)."
    fi
  fi
}

# ── Root-/Umgebungsprüfung ──────────────────────────────────────────────────
require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root auf dem Proxmox-Host ausführen (sudo -i)."
  command -v pct >/dev/null 2>&1 || die "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
  for tool in pvesm pveam pvesh curl sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool nicht gefunden – Proxmox-Host-Tools unvollständig."
  done
  TMP_DIR=$(mktemp -d /tmp/lifeos-installer.XXXXXX)
}

# ── Host-Helfer ─────────────────────────────────────────────────────────────
host_arch() {
  case "$(uname -m 2>/dev/null || echo unbekannt)" in
    x86_64)        echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *)             echo "" ;;
  esac
}

gen_pass() {
  local n="${1:-20}" p=""
  while ((${#p} < n)); do
    p+=$(openssl rand -base64 48 2>/dev/null | tr -dc 'A-Za-z0-9' || true)
    [[ -n "$p" ]] || p="LifeOsFallback$(date +%s)"
  done
  printf '%s' "${p:0:$n}"
}

find_free_id() {
  local id="" used
  if command -v pvesh >/dev/null 2>&1; then
    id=$(pvesh get /cluster/nextid 2>/dev/null | tr -d '[:space:]' || true)
  fi
  if [[ "$id" =~ ^[0-9]+$ && "$id" -ge 100 ]]; then
    echo "$id"
    return 0
  fi
  used=$({ pct list 2>/dev/null; qm list 2>/dev/null; } | awk 'NR>1 {print $1}' || true)
  id=100
  while grep -qx "$id" <<< "$used"; do
    id=$((id + 1))
  done
  echo "$id"
}

validate_ctid_free() {
  local id="$1"
  [[ "$id" =~ ^[0-9]+$ ]] || { err "CTID muss numerisch sein."; return 1; }
  ((id >= 100 && id <= 999999999)) || { err "CTID muss zwischen 100 und 999999999 liegen."; return 1; }
  if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
    err "ID $id ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

find_ct_id_by_hostname() {
  pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" 'NR>1 && $NF==h {print $1; exit}' || true
}

resolve_ct_id() {
  if [[ -n "$CT_ID" ]]; then
    if pct status "$CT_ID" &>/dev/null; then
      echo "$CT_ID"
    else
      warn "Kein Container mit ID $CT_ID gefunden." >&2
    fi
    return 0
  fi
  find_ct_id_by_hostname
}

ensure_ct_running() {
  local id="$1" state
  state=$(pct status "$id" 2>/dev/null || echo "unknown")
  if [[ "$state" == *"running"* ]]; then
    return 0
  fi
  warn "Container $id läuft nicht (Status: ${state}) – starte ihn ..."
  pct start "$id" >/dev/null 2>&1 || true
  local i
  for i in $(seq 1 30); do
    if pct status "$id" 2>/dev/null | grep running >/dev/null; then
      return 0
    fi
    sleep 1
  done
  die "Container $id konnte nicht gestartet werden (pct start $id)."
}

wait_for_ct_network() {
  local id="$1" tries=0 ip=""
  info "Warte auf Netzwerk im Container (DHCP) ..."
  while (( tries < 60 )); do
    ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
    if [[ -z "$ip" ]]; then
      ip=$(pct exec "$id" -- ip -4 -o addr show dev eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    fi
    if [[ -n "$ip" ]]; then
      CT_IP_ADDR="$ip"
      ok "Container-IP: $ip"
      return 0
    fi
    tries=$((tries + 1))
    sleep 1
  done
  err "Container hat nach 60 s keine IPv4-Adresse bekommen."
  info "Prüfe: pct exec $id -- ip a  und DHCP am Bridge-Interface ($CT_BRIDGE)"
  return 1
}

get_ct_ip() {
  local id="$1" ip=""
  ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
  if [[ -z "$ip" ]]; then
    ip=$(pct exec "$id" -- ip -4 -o addr show dev eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
  fi
  printf '%s' "$ip"
}

verify_ct_dns() {
  local id="$1" ok_count=0 tries=0
  info "Prüfe DNS im Container (3x hintereinander) ..."
  while (( tries < 15 )); do
    if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
      ok_count=$((ok_count + 1))
      if (( ok_count >= 3 )); then
        ok "DNS im Container funktioniert (3x bestätigt)"
        return 0
      fi
    else
      ok_count=0
    fi
    tries=$((tries + 1))
    sleep 1
  done

  local host_ns ns_list
  host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -n1 || true)
  ns_list="${host_ns:+$host_ns }1.1.1.1 8.8.8.8 9.9.9.9"
  warn "DNS im Container defekt – schreibe Fallback-Nameserver ($ns_list)"
  # shellcheck disable=SC2086  # ns_list soll in Wörter zerfallen
  pct exec "$id" -- sh -c "printf 'nameserver %s\n' $ns_list > /etc/resolv.conf" || true
  pct exec "$id" -- bash -c 'mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf "make_resolv_conf() { :; }\n" > /etc/dhcp/dhclient-enter-hooks.d/no-dns' || true
  if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
    ok "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt"
    return 0
  fi
  die "DNS im Container weiterhin ohne Funktion (auch mit Fallback).
  Prüfe: pct exec $id -- cat /etc/resolv.conf && pct exec $id -- ping -c2 1.1.1.1
  Firewall/Router: ausgehende DNS-Anfragen (Port 53) im Bridge-Netz erlauben."
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
select_storage() {
  if [[ -n "$CT_STORAGE" ]]; then
    if ! pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' | grep -x "$CT_STORAGE" >/dev/null; then
      die "Storage '$CT_STORAGE' existiert nicht oder unterstützt kein rootdir."
    fi
    warn "Storage '${CT_STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
    return
  fi

  # pvesm status: Name Type Status Total Used Available %. PVE 9 druckt KiB
  # (Header enthält "KiB"), ältere Versionen Bytes – der Header verrät die Einheit.
  local -a rows=()
  mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4
      avail = $(NF-1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }')

  local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
  local row name type total_gb avail_gb reserve_gb fits
  for row in "${rows[@]}"; do
    read -r name type total_gb avail_gb <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
        reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_DISK" -v r="$reserve_gb" \
          'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        ((fits)) && [[ -z "$thin_pick" ]] && { thin_pick="$name"; thin_pick_avail="$avail_gb"; }
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        ((fits)) && [[ -z "$other_pick" ]] && { other_pick="$name"; other_pick_avail="$avail_gb"; }
        ;;
    esac
  done

  if [[ -n "$thin_pick" ]]; then
    CT_STORAGE="$thin_pick"
    info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    CT_STORAGE="$other_pick"
    info "Storage automatisch gewählt: ${CT_STORAGE} (${other_pick_avail} GB frei)"
    info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${CT_STORAGE}."
  else
    err "Kein Storage hat genug freien Platz für ${CT_DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    info "pvesm status prüfen, aufräumen, kleineres --disk wählen oder --storage explizit setzen."
    exit 1
  fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
  CURRENT_STAGE="Template"
  local arch volid tpl
  arch=$(host_arch)
  [[ -n "$arch" ]] || die "Host-Architektur nicht unterstützt/erkennbar ($(uname -m))."

  # LifeOS 2 benötigt PHP >= 8.3 (Laravel 13) → Debian 13 (PHP 8.4).
  # Debian 12 (PHP 8.2) wird bewusst NICHT verwendet.
  volid=$(pveam list local 2>/dev/null | awk '{print $1}' \
    | grep -E "debian-13-standard_.*_${arch}\.(tar\.zst|tar\.xz)$" | sort -V | tail -n1 || true)

  if [[ -z "$volid" ]]; then
    info "Aktualisiere Template-Liste (pveam update)"
    pveam update >/dev/null 2>&1 || true

    tpl=$(pveam available --section system 2>/dev/null | awk '{print $2}' \
      | grep -E "^debian-13-standard_.*_${arch}\.(tar\.zst|tar\.xz)$" | sort -V | tail -n1 || true)
    [[ -n "$tpl" ]] || die "Kein Debian-13-Template für Architektur ${arch} in 'pveam available' gefunden (PHP 8.3+ nötig)."

    info "Lade Template ${tpl}"
    pveam download local "$tpl" >/dev/null 2>&1 || true
    volid=$(pveam list local 2>/dev/null | awk '{print $1}' | grep -F "$tpl" | head -n1 || true)
    [[ -n "$volid" ]] || die "Template ${tpl} wurde nicht in Storage 'local' gefunden (pveam list local)."
  fi
  TEMPLATE_VOLID="$volid"
  ok "Template: ${TEMPLATE_VOLID}"
}

# ── Release-Auflösung & Download ────────────────────────────────────────────
resolve_release_tag() {
  local tag="$UPSTREAM_VERSION"
  if [[ -z "$tag" ]]; then
    tag=$(curl -fsSL --max-time 20 \
      "https://api.github.com/repos/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/releases/latest" 2>/dev/null \
      | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true)
    if [[ -z "$tag" ]]; then
      warn "GitHub-Release-API nicht erreichbar – verwende Fallback ${UPSTREAM_FALLBACK_VERSION}." >&2
      tag="$UPSTREAM_FALLBACK_VERSION"
    fi
  fi
  tag="v${tag#v}"
  printf '%s' "$tag"
}

download_release() {
  CURRENT_STAGE="Release-Download"
  RELEASE_TAG=$(resolve_release_tag)
  local zip_name="lifeos-${RELEASE_TAG}.zip"
  local base_url="https://github.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/releases/download/${RELEASE_TAG}"
  ZIP_FILE="$TMP_DIR/$zip_name"
  local sha_file="$TMP_DIR/${zip_name}.sha256"

  info "Lade LifeOS-Release ${RELEASE_TAG} (offizielles Release-ZIP) ..."
  curl -fsSL --retry 3 --max-time 300 -o "$ZIP_FILE" "${base_url}/${zip_name}" \
    || die "Release-ZIP ${zip_name} konnte nicht geladen werden (${base_url}/${zip_name})."
  curl -fsSL --retry 3 --max-time 60 -o "$sha_file" "${base_url}/${zip_name}.sha256" \
    || die "SHA-256-Datei zu ${zip_name} konnte nicht geladen werden."

  local expected actual
  expected=$(awk '{print $1}' "$sha_file" | head -n1 | tr -d '[:space:]')
  actual=$(sha256sum "$ZIP_FILE" | awk '{print $1}')
  if ! [[ "$expected" =~ ^[a-f0-9]{64}$ ]] || [[ "$actual" != "$expected" ]]; then
    die "SHA-256-Prüfung fehlgeschlagen für ${zip_name} (erwartet: ${expected:-?}, erhalten: ${actual})."
  fi
  ZIP_SHA="$actual"
  ok "Release ${RELEASE_TAG} geladen, SHA-256 verifiziert (${actual:0:12}…)"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${CT_BRIDGE}"
  if [[ "$CT_IP" != "dhcp" ]]; then
    net+=",ip=${CT_IP}"
    [[ -n "$CT_GATEWAY" ]] && net+=",gw=${CT_GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CT_ID" "$TEMPLATE_VOLID"
    --hostname "$CT_HOSTNAME"
    --cores "$CT_CORES"
    --memory "$CT_MEMORY"
    --swap "$CT_SWAP"
    --rootfs "${CT_STORAGE}:${CT_DISK}"
    --net0 "$net"
    --unprivileged 1
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --password "$CT_PASSWORD"
    --description "${APP_TITLE} – ${UPSTREAM_REPO_URL}"
  )

  info "Erstelle Container ${CT_ID} (${CT_HOSTNAME}): ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_DISK} GB Disk, ${CT_STORAGE}"
  pct create "${args[@]}"
  ok "Container ${CT_ID} erstellt"
}

verify_ct_started() {
  local id="$1" state out=""
  state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
  if [[ "$state" == "running" ]]; then
    ok "Container $id läuft (Status: running)"
    return 0
  fi
  warn "Container $id läuft nicht (Status: ${state:-unbekannt}) – versuche pct start ..."
  out=$(pct start "$id" 2>&1 || true)
  local i
  for i in $(seq 1 10); do
    sleep 1
    state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" == "running" ]]; then
      warn "Container $id läuft nach manuellem pct start."
      return 0
    fi
  done
  die "Container $id startet nicht.
  pct start sagte: ${out:-<keine Ausgabe>}
  Häufigste Ursache: Template-Architektur ≠ Host-Architektur ($(uname -m) → $(host_arch || echo unbekannt)).
  Manuell prüfen: pct start $id && pct status $id"
}

# ── Verifikation ────────────────────────────────────────────────────────────
http_check() { # URL MARKER [FOLLOW] – gibt Code zurück, Body in $HTTP_BODY
  local url="$1" marker="$2" follow="${3:-1}" resp=""
  HTTP_BODY=""
  local -a curl_args=(-s --max-time 8 -w $'\n%{http_code}')
  [[ "$follow" == "1" ]] && curl_args+=(-L)
  resp=$(curl "${curl_args[@]}" "$url" 2>/dev/null || true)
  HTTP_CODE="${resp##*$'\n'}"
  HTTP_BODY="${resp%$'\n'*}"
  [[ -n "$HTTP_CODE" ]] || HTTP_CODE="000"
  if [[ "$HTTP_CODE" == "200" ]] && grep -qiE -- "$marker" <<< "$HTTP_BODY"; then
    return 0
  fi
  return 1
}

verify_installation() {
  CURRENT_STAGE="Verifikation"
  local ct="$1" ip="$2" port="$3" ok_flag=1 svc
  [[ -n "$ip" ]] || die "Keine IP für Container $ct – Verifikation nicht möglich."

  for svc in mariadb apache2 lifeos; do
    if pct exec "$ct" -- systemctl is-active --quiet "$svc"; then
      ok "Service ${svc} ist aktiv"
    else
      err "Service ${svc} ist NICHT aktiv"
      ok_flag=0
    fi
  done

  local i web_ok=0
  for i in $(seq 1 30); do
    if http_check "http://${ip}:${port}/login.php" 'Sign in|Edi Life OS|LifeOS'; then
      web_ok=1
      break
    fi
    sleep 1
  done
  if ((web_ok)); then
    ok "Web-UI antwortet unter http://${ip}:${port}/login.php (HTTP 200, Anmeldeseite)"
  else
    err "Web-UI antwortet nicht wie erwartet auf Port ${port} (letzter HTTP-Code: ${HTTP_CODE:-000})"
    ok_flag=0
  fi

  if ((ok_flag == 0)); then
    info "---- Diagnose ----"
    pct exec "$ct" -- systemctl status apache2 mariadb lifeos --no-pager -l 2>&1 | tail -n 30 || true
    pct exec "$ct" -- journalctl -u apache2 -u mariadb -u lifeos -n 60 --no-pager 2>&1 | tail -n 60 || true
    pct exec "$ct" -- bash -c 'tail -n 60 /var/log/apache2/lifeos-error.log 2>/dev/null; tail -n 80 /var/log/lifeos-setup.log 2>/dev/null; find /opt/lifeos/laravel/storage/logs -maxdepth 1 -type f -exec tail -n 40 {} + 2>/dev/null' 2>&1 || true
    err "Verifikation fehlgeschlagen – siehe Ausgabe oben."
    return 1
  fi
}

# ── In-Container-Script ─────────────────────────────────────────────────────
write_inner_script() {
  cat > "$TMP_DIR/lifeos-setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# In-Container-Setup für LifeOS – wird per `pct exec` als root ausgeführt.
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
umask 022

log()  { echo ">>> $*"; }
ok()   { echo "    ✔ $*"; }
die()  { echo "✘ $*" >&2; exit 1; }
on_error() { echo "✘ Inner-Setup-Fehler: Exit $? in Zeile $LINENO: $BASH_COMMAND" >&2; }
trap on_error ERR

APP_DIR="${LIFEOS_DIR:-/opt/lifeos}"
PORT="${LIFEOS_PORT:-8080}"
MODE="${LIFEOS_MODE:-install}"
SERVICE_USER="www-data"
ENV_FILE="/etc/lifeos/install.env"
CRED_FILE="/root/lifeos.credentials"
ZIP_FILE="/root/lifeos-release.zip"
ZIP_SHA="${LIFEOS_ZIP_SHA:-}"
VERSION="${LIFEOS_VERSION:-unbekannt}"

: "${MODE:?LIFEOS_MODE fehlt}"
[[ "$PORT" =~ ^[0-9]+$ ]] || die "Ungültiger Port: $PORT"
[[ "$MODE" == "install" || "$MODE" == "update" ]] || die "Ungültiger Modus: $MODE"

# Gespeicherte Werte (idempotenter Re-Run / Update)
STORED_PORT="" STORED_USER="" STORED_PASSWORD="" STORED_DB_NAME="" STORED_DB_USER=""
STORED_DB_PASSWORD="" STORED_API_TOKEN="" STORED_TIMEZONE=""
if [ -f "$ENV_FILE" ]; then
  # shellcheck disable=SC1090
  . "$ENV_FILE"
fi

DB_NAME="${STORED_DB_NAME:-${LIFEOS_DB_NAME:-lifeos}}"
DB_USER="${STORED_DB_USER:-${LIFEOS_DB_USER:-lifeos}}"
DB_PASSWORD="${STORED_DB_PASSWORD:-${LIFEOS_DB_PASSWORD:-}}"
ADMIN_USER="${STORED_USER:-${LIFEOS_ADMIN_USER:-admin}}"
ADMIN_PASSWORD="${STORED_PASSWORD:-${LIFEOS_ADMIN_PASSWORD:-}}"
API_TOKEN="${STORED_API_TOKEN:-${LIFEOS_API_TOKEN:-}}"
TZ_VALUE="${STORED_TIMEZONE:-${LIFEOS_TIMEZONE:-Europe/Berlin}}"
PORT="${STORED_PORT:-$PORT}"

[[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "Ungültiger DB-Name: $DB_NAME"
[[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] || die "Ungültiger DB-Benutzer: $DB_USER"
[[ "$PORT" =~ ^[0-9]+$ ]] || die "Ungültiger Port: $PORT"

# ── Release-ZIP: Integrität im Container prüfen ─────────────────────────────
[ -f "$ZIP_FILE" ] || die "Release-ZIP fehlt unter ${ZIP_FILE}."
if [ -n "$ZIP_SHA" ]; then
  actual_sha=$(sha256sum "$ZIP_FILE" | awk '{print $1}')
  [ "$actual_sha" = "$ZIP_SHA" ] || die "SHA-256 im Container weicht ab (erwartet ${ZIP_SHA}, erhalten ${actual_sha})."
  ok "Release-ZIP SHA-256 im Container bestätigt"
fi

# ── DNS: Host-Resolver übernehmen und gegen DHCP-Überschreiben schützen ─────
if [ -n "${LIFEOS_HOST_DNS:-}" ]; then
  log "DNS festschreiben (${LIFEOS_HOST_DNS}, 1.1.1.1, 9.9.9.9) ..."
  mkdir -p /etc/dhcp/dhclient-enter-hooks.d
  printf '# LifeOS-Proxmox: resolv.conf nicht von DHCP überschreiben lassen\nmake_resolv_conf() { :; }\n' \
    > /etc/dhcp/dhclient-enter-hooks.d/no-dns
  { echo "nameserver ${LIFEOS_HOST_DNS}"; echo "nameserver 1.1.1.1"; echo "nameserver 9.9.9.9"; } > /etc/resolv.conf
fi
chmod 0644 /etc/resolv.conf /etc/hosts /etc/nsswitch.conf 2>/dev/null || true

# ── apt-Sandbox: _apt muss DNS auflösen können, sonst als root laufen lassen ─
APT_OPTS=(-o Acquire::Retries=3)
if command -v runuser >/dev/null 2>&1 && id _apt >/dev/null 2>&1; then
  if ! runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
    chmod 0644 /etc/resolv.conf /etc/hosts /etc/nsswitch.conf 2>/dev/null || true
    if ! runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
      APT_OPTS+=(-o APT::Sandbox::User=root)
      mkdir -p /etc/apt/apt.conf.d
      printf 'APT::Sandbox::User "root";\n' > /etc/apt/apt.conf.d/99lifeos-sandbox
    fi
  fi
fi

log "Pakete installieren (Apache, PHP 8.4, MariaDB, unzip) ..."
apt-get "${APT_OPTS[@]}" update -qq
apt-get "${APT_OPTS[@]}" install -y -qq --no-install-recommends \
  apache2 \
  libapache2-mod-php \
  php-cli \
  php-mysql \
  php-mbstring \
  php-xml \
  php-curl \
  php-zip \
  mariadb-server \
  mariadb-client \
  unzip \
  ca-certificates \
  curl \
  openssl \
  iproute2
apt-get clean
php -v | head -n1

if ! php -r 'exit(version_compare(PHP_VERSION, "8.3.0", ">=") ? 0 : 1);'; then
  die "PHP >= 8.3 erforderlich (Laravel 13), gefunden: $(php -r 'echo PHP_VERSION;' 2>/dev/null || echo unbekannt). Debian-13-Template verwenden."
fi
for ext in pdo_mysql mbstring curl fileinfo xml; do
  php -m | grep -ix "$ext" >/dev/null || die "PHP-Erweiterung fehlt: $ext"
done

log "Zeitzone und Hostname einrichten ..."
if command -v timedatectl >/dev/null 2>&1; then
  timedatectl set-timezone "$TZ_VALUE" >/dev/null 2>&1 || true
fi
if ! grep -qE "[[:space:]]${LIFEOS_HOSTNAME:-lifeos}([[:space:]]|$)" /etc/hosts 2>/dev/null; then
  echo "127.0.1.1 ${LIFEOS_HOSTNAME:-lifeos}" >> /etc/hosts
fi

log "MariaDB starten und Datenbank vorbereiten ..."
systemctl enable --now mariadb >/dev/null 2>&1 || systemctl start mariadb || true
for _i in $(seq 1 30); do
  mariadb-admin ping --silent >/dev/null 2>&1 && break
  sleep 1
done
mariadb-admin ping --silent >/dev/null 2>&1 || die "MariaDB nimmt keine Verbindungen an."

# Update: config.php ist führend – DB-Zugang von dort übernehmen, damit
# ALTER USER und App-Config niemals auseinanderlaufen.
read_cfg() { # KEY
  LIFEOS_CFG_FILE="$APP_DIR/config.php" LIFEOS_CFG_KEY="$1" php -r '
    $c = @require getenv("LIFEOS_CFG_FILE");
    if (!is_array($c)) { exit(0); }
    $v = $c[getenv("LIFEOS_CFG_KEY")] ?? "";
    echo is_scalar($v) ? (string) $v : "";
  ' 2>/dev/null || true
}
if [ "$MODE" = "update" ]; then
  [ -f "$APP_DIR/config.php" ] || die "Keine LifeOS-Installation unter ${APP_DIR} (config.php fehlt) – bitte neu installieren."
  CFG_DB_NAME=$(read_cfg db_name); [ -n "$CFG_DB_NAME" ] && DB_NAME="$CFG_DB_NAME"
  CFG_DB_USER=$(read_cfg db_user); [ -n "$CFG_DB_USER" ] && DB_USER="$CFG_DB_USER"
  CFG_DB_PASS=$(read_cfg db_password); [ -n "$CFG_DB_PASS" ] && DB_PASSWORD="$CFG_DB_PASS"
  CFG_TZ=$(read_cfg timezone); [ -n "$CFG_TZ" ] && TZ_VALUE="$CFG_TZ"
  CFG_API_TOKEN=$(read_cfg api_token); [ -n "$CFG_API_TOKEN" ] && API_TOKEN="$CFG_API_TOKEN"
  CFG_USER=$(read_cfg username); [ -z "$ADMIN_USER" ] && [ -n "$CFG_USER" ] && ADMIN_USER="$CFG_USER"
  ok "Update-Modus: DB-Zugang aus config.php übernommen"
fi

[ -n "$DB_PASSWORD" ] || die "DB-Passwort fehlt."
[[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "Ungültiger DB-Name (config.php): $DB_NAME"
[[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] || die "Ungültiger DB-Benutzer (config.php): $DB_USER"

mariadb -e "CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
mariadb -e "CREATE USER IF NOT EXISTS '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';"
mariadb -e "ALTER USER '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';"
mariadb -e "GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'localhost'; FLUSH PRIVILEGES;"
ok "Datenbank ${DB_NAME} und Benutzer ${DB_USER} bereit"

log "PHP-Konfiguration (LifeOS-Empfehlungen) ..."
for _d in /etc/php/*/apache2/conf.d /etc/php/*/cli/conf.d; do
  [ -d "$_d" ] || continue
  cat > "$_d/99-lifeos.ini" <<'PHPINI'
memory_limit = 256M
upload_max_filesize = 64M
post_max_size = 64M
max_execution_time = 120
date.timezone = Europe/Berlin
PHPINI
done

# ── Release entpacken (Staging) ─────────────────────────────────────────────
extract_release() { # ZIEL
  local dest="$1"
  rm -rf "$dest"; mkdir -p "$dest"
  unzip -q "$ZIP_FILE" -d "$dest"
  [ -f "$dest/config.example.php" ] || die "Release-ZIP unvollständig (config.example.php fehlt)."
  [ -f "$dest/laravel/public/index.php" ] || die "Release-ZIP unvollständig (laravel/public/index.php fehlt)."
  [ -f "$dest/laravel/vendor/autoload.php" ] || die "Release-ZIP unvollständig (Composer-Dependencies fehlen)."
}

write_config_php() {
  local cfg="$1"
  LIFEOS_CFG_FILE="$cfg" \
  LIFEOS_CFG_USER="$ADMIN_USER" \
  LIFEOS_CFG_PASS="$ADMIN_PASSWORD" \
  LIFEOS_CFG_DB_NAME="$DB_NAME" \
  LIFEOS_CFG_DB_USER="$DB_USER" \
  LIFEOS_CFG_DB_PASS="$DB_PASSWORD" \
  LIFEOS_CFG_API_TOKEN="$API_TOKEN" \
  LIFEOS_CFG_TZ="$TZ_VALUE" \
  php -r '
    $c = [
      "db_host" => "127.0.0.1",
      "db_port" => 3306,
      "db_name" => getenv("LIFEOS_CFG_DB_NAME"),
      "db_user" => getenv("LIFEOS_CFG_DB_USER"),
      "db_password" => getenv("LIFEOS_CFG_DB_PASS"),
      "username" => getenv("LIFEOS_CFG_USER"),
      "password" => getenv("LIFEOS_CFG_PASS"),
      "api_token" => getenv("LIFEOS_CFG_API_TOKEN"),
      "api_user_id" => 1,
      "api_allow_secret_notes" => false,
      "secret_key" => "",
      "timezone" => getenv("LIFEOS_CFG_TZ"),
      "weather_latitude" => 52.5200,
      "weather_longitude" => 13.4050,
      "weather_location" => "Berlin",
      "trust_proxy" => false,
    ];
    $out = "<?php\n\n// Erzeugt vom LifeOS-Proxmox-Installer. Enthält echte Credentials – nicht committen.\nreturn " . var_export($c, true) . ";\n";
    if (file_put_contents(getenv("LIFEOS_CFG_FILE"), $out) === false) { fwrite(STDERR, "config.php nicht schreibbar\n"); exit(1); }
  '
  chown root:"$SERVICE_USER" "$cfg"
  chmod 640 "$cfg"
}

write_laravel_env() {
  local envfile="$APP_DIR/laravel/.env"
  [ -f "$envfile" ] && return 0
  cat > "$envfile" <<'ENVFILE'
APP_NAME=LifeOS
APP_ENV=production
APP_DEBUG=false
SESSION_DRIVER=file
SESSION_COOKIE=lifeos_session
ENVFILE
  chown "$SERVICE_USER:$SERVICE_USER" "$envfile"
  chmod 640 "$envfile"
}

attachments_dir() {
  LIFEOS_APP_DIR="$APP_DIR" php -r 'echo "/opt/.lifeos-files-" . substr(hash("sha256", getenv("LIFEOS_APP_DIR")), 0, 12);'
}

ensure_writable_dirs() {
  mkdir -p "$APP_DIR/laravel/bootstrap/cache" \
           "$APP_DIR/laravel/storage/framework/cache" \
           "$APP_DIR/laravel/storage/framework/sessions" \
           "$APP_DIR/laravel/storage/framework/views" \
           "$APP_DIR/laravel/storage/logs"
  local att; att=$(attachments_dir)
  install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 700 "$att"
  chown -R "$SERVICE_USER:$SERVICE_USER" \
    "$APP_DIR/laravel/storage" "$APP_DIR/laravel/bootstrap/cache" "$att"
  chmod 700 "$att"
  ok "Private Anhänge: ${att}"
}

configure_apache() {
  log "Apache konfigurieren (Port ${PORT}, DocumentRoot ${APP_DIR}/laravel/public) ..."
  cat > /etc/apache2/ports.conf <<APACHEPORTS
Listen ${PORT}
APACHEPORTS
  cat > /etc/apache2/sites-available/lifeos.conf <<APACHECONF
<VirtualHost *:${PORT}>
    ServerName ${LIFEOS_HOSTNAME:-lifeos}
    DocumentRoot ${APP_DIR}/laravel/public

    <Directory ${APP_DIR}/laravel/public>
        Options +FollowSymLinks -Indexes
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog \${APACHE_LOG_DIR}/lifeos-error.log
    CustomLog \${APACHE_LOG_DIR}/lifeos-access.log combined
</VirtualHost>
APACHECONF
  a2dissite 000-default >/dev/null 2>&1 || true
  a2ensite lifeos >/dev/null
  a2enmod rewrite headers >/dev/null 2>&1 || true
  apache2ctl configtest
  systemctl enable apache2 >/dev/null 2>&1 || true
  systemctl restart apache2
}

write_healthcheck() {
  cat > /usr/local/bin/lifeos-healthcheck <<'CHECK'
#!/usr/bin/env bash
# LifeOS Boot-/Health-Check (von lifeos.service aufgerufen).
set -euo pipefail
PORT="8080"
if [ -f /etc/lifeos/install.env ]; then
  p="$(sed -n "s/^STORED_PORT='\(.*\)'/\1/p" /etc/lifeos/install.env | head -n1)"
  [ -n "$p" ] && PORT="$p"
fi
for _ in $(seq 1 30); do
  mariadb-admin ping --silent 2>/dev/null && break
  sleep 2
done
mariadb-admin ping --silent || { echo "MariaDB antwortet nicht" >&2; exit 1; }
for _ in $(seq 1 20); do
  curl -fs -m 10 "http://127.0.0.1:${PORT}/login.php" >/dev/null 2>&1 && break
  sleep 2
done
curl -fs -m 10 "http://127.0.0.1:${PORT}/login.php" >/dev/null \
  || { echo "LifeOS Web UI antwortet nicht auf :${PORT}" >&2; exit 1; }
echo "LifeOS OK (DB + http://127.0.0.1:${PORT}/login.php)"
CHECK
  chmod 755 /usr/local/bin/lifeos-healthcheck

  cat > /etc/systemd/system/lifeos.service <<'UNIT'
[Unit]
Description=LifeOS Stack (Apache + MariaDB Health-Check)
Documentation=https://github.com/edrisranjbar/lifeos
After=network-online.target apache2.service mariadb.service
Wants=network-online.target apache2.service mariadb.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/lifeos-healthcheck
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable lifeos >/dev/null 2>&1 || true
}

init_database() {
  log "Datenbank-Schema initialisieren und Bootstrap-Login anlegen ..."
  local users
  users=$(LIFEOS_APP_DIR="$APP_DIR" runuser -u "$SERVICE_USER" -- env LIFEOS_APP_DIR="$APP_DIR" php -r '
    require getenv("LIFEOS_APP_DIR") . "/db.php";
    $db = life_os_db();
    echo (int) $db->query("SELECT COUNT(*) FROM app_users")->fetchColumn();
  ' 2>&1) || die "Datenbank-Initialisierung fehlgeschlagen: $users"
  [[ "$users" =~ ^[0-9]+$ ]] || die "Datenbank-Initialisierung lieferte unerwartete Ausgabe: $users"
  ok "Datenbank-Schema bereit (app_users: ${users})"
}

save_env_file() {
  mkdir -p /etc/lifeos
  cat > "$ENV_FILE" <<ENVFILE
STORED_PORT='${PORT}'
STORED_USER='${ADMIN_USER}'
STORED_PASSWORD='${ADMIN_PASSWORD}'
STORED_DB_NAME='${DB_NAME}'
STORED_DB_USER='${DB_USER}'
STORED_DB_PASSWORD='${DB_PASSWORD}'
STORED_API_TOKEN='${API_TOKEN}'
STORED_TIMEZONE='${TZ_VALUE}'
STORED_VERSION='${VERSION}'
ENVFILE
  chmod 600 "$ENV_FILE"
  chown root:root "$ENV_FILE"
}

save_cred_file() {
  local att; att=$(attachments_dir)
  cat > "$CRED_FILE" <<CREDFILE
LifeOS (Edi Life OS) – Zugangsdaten (Container ${LIFEOS_HOSTNAME:-lifeos})
==========================================================
URL           : http://<CT-IP>:${PORT}/
Benutzername  : ${ADMIN_USER}
Passwort      : ${ADMIN_PASSWORD}
Version       : ${VERSION}
Zeitzone      : ${TZ_VALUE}
Datenbank     : ${DB_NAME} (Benutzer ${DB_USER})
DB-Passwort   : ${DB_PASSWORD}
API-Token     : ${API_TOKEN:-<deaktiviert>}
App-Verzeichnis: ${APP_DIR}
Anhänge       : ${att}
CREDFILE
  chmod 600 "$CRED_FILE"
}

# ── Update-Modus ────────────────────────────────────────────────────────────
if [ "$MODE" = "update" ]; then
  log "LifeOS-Update im Container (Release ${VERSION}) ..."
  STAGE="/opt/.lifeos-stage.$$"
  OLD="/opt/.lifeos-old.$$"
  systemctl stop apache2 >/dev/null 2>&1 || true
  extract_release "$STAGE"
  cp -a "$APP_DIR/config.php" "$STAGE/config.php"
  rm -rf "$STAGE/laravel/storage"
  cp -a "$APP_DIR/laravel/storage" "$STAGE/laravel/storage"
  if [ -f "$APP_DIR/laravel/.env" ]; then cp -a "$APP_DIR/laravel/.env" "$STAGE/laravel/.env"; fi
  mv "$APP_DIR" "$OLD"
  mv "$STAGE" "$APP_DIR"
  rm -rf "$OLD"
  chown -R "$SERVICE_USER:$SERVICE_USER" "$APP_DIR"
  chown root:"$SERVICE_USER" "$APP_DIR/config.php"
  chmod 640 "$APP_DIR/config.php"
  ensure_writable_dirs
  configure_apache
  write_healthcheck
  init_database
  save_env_file
  save_cred_file
  systemctl start apache2
  ok "Update auf ${VERSION} abgeschlossen – config.php, Daten und Anhänge erhalten."
  exit 0
fi

# ── Installationsmodus ──────────────────────────────────────────────────────
log "LifeOS ${VERSION} installieren ..."
[ -n "$ADMIN_PASSWORD" ] || die "LifeOS-Passwort fehlt."
[[ "$ADMIN_USER" =~ ^[A-Za-z0-9._@+-]{1,64}$ ]] || die "Ungültiger LifeOS-Benutzer: $ADMIN_USER"
[[ "$DB_PASSWORD" =~ ^[A-Za-z0-9._@#%+=-]{8,128}$ ]] || die "DB-Passwort enthält unzulässige Zeichen."
[[ "$ADMIN_PASSWORD" =~ ^[A-Za-z0-9._@#%+=!-]{6,128}$ ]] || die "LifeOS-Passwort enthält unzulässige Zeichen."
if [ -f "$APP_DIR/config.php" ]; then
  die "${APP_DIR} enthält bereits eine LifeOS-Installation – bitte --update nutzen."
fi

if [ -d "$APP_DIR" ] && [ -n "$(ls -A "$APP_DIR" 2>/dev/null || true)" ]; then
  log "Unvollständiges Verzeichnis wird geleert: $APP_DIR"
  find "$APP_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
fi
extract_release "$APP_DIR"

write_config_php "$APP_DIR/config.php"
write_laravel_env
chown -R "$SERVICE_USER:$SERVICE_USER" "$APP_DIR"
chown root:"$SERVICE_USER" "$APP_DIR/config.php"
chmod 640 "$APP_DIR/config.php"
ensure_writable_dirs
configure_apache
write_healthcheck
init_database
save_env_file
save_cred_file
systemctl enable apache2 mariadb >/dev/null 2>&1 || true

log "Abschluss-Verifikation im Container ..."
systemctl enable --now apache2 mariadb lifeos >/dev/null 2>&1 || true
for _i in $(seq 1 15); do
  curl -fs -m 10 "http://127.0.0.1:${PORT}/login.php" >/dev/null 2>&1 && break
  sleep 1
done
curl -fs -m 10 "http://127.0.0.1:${PORT}/login.php" >/dev/null \
  || { tail -n 40 /var/log/apache2/lifeos-error.log 2>/dev/null || true; die "Web UI antwortet nicht auf :${PORT}"; }
ok "Web UI antwortet auf http://127.0.0.1:${PORT}/login.php"
chmod 600 /var/log/lifeos-setup.log 2>/dev/null || true
ok "LifeOS ${VERSION} installiert (Port ${PORT})."
INNEREOF
}

run_inner_setup() {
  local ct_id="$1" mode="$2" ip="$3" port="$4"
  CURRENT_STAGE="App-Installation"
  header "⚙️  LifeOS im Container ${ct_id} einrichten (Modus: ${mode})"
  write_inner_script
  pct push "$ct_id" "$TMP_DIR/lifeos-setup-inner.sh" /root/lifeos-setup-inner.sh
  pct push "$ct_id" "$ZIP_FILE" /root/lifeos-release.zip

  local host_dns=""
  host_dns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -n1 || true)

  local -a env_args=(
    LIFEOS_MODE="$mode"
    LIFEOS_PORT="$port"
    LIFEOS_DIR="$APP_DIR"
    LIFEOS_VERSION="$RELEASE_TAG"
    LIFEOS_ZIP_SHA="$ZIP_SHA"
    LIFEOS_HOSTNAME="$CT_HOSTNAME"
  )
  if [[ "$mode" == "install" ]]; then
    env_args+=(
      LIFEOS_DB_NAME="$DB_NAME"
      LIFEOS_DB_USER="$DB_USER"
      LIFEOS_DB_PASSWORD="$DB_PASSWORD"
      LIFEOS_ADMIN_USER="$ADMIN_USER"
      LIFEOS_ADMIN_PASSWORD="$ADMIN_PASSWORD"
      LIFEOS_API_TOKEN="$API_TOKEN"
      LIFEOS_TIMEZONE="$TIMEZONE"
      LIFEOS_HOST_DNS="${host_dns:-1.1.1.1}"
    )
  fi

  # pipefail, damit ein Inner-Crash nicht durch `tee` maskiert wird.
  pct exec "$ct_id" -- env "${env_args[@]}" bash -c \
    'set -o pipefail; bash /root/lifeos-setup-inner.sh 2>&1 | tee /var/log/lifeos-setup.log'
  rm -f "$TMP_DIR/lifeos-setup-inner.sh" 2>/dev/null || true
}

# ── Zugangsdaten aus dem Container ──────────────────────────────────────────
get_ct_env() { # <ct-id> <KEY>
  local ct_id="$1" key="$2"
  case "$key" in
    STORED_PORT|STORED_USER|STORED_PASSWORD|STORED_DB_NAME|STORED_DB_USER|STORED_DB_PASSWORD|STORED_API_TOKEN|STORED_TIMEZONE|STORED_VERSION) ;;
    *) return 0 ;;
  esac
  pct exec "$ct_id" -- sed -n "s/^${key}='\(.*\)'/\1/p" /etc/lifeos/install.env 2>/dev/null | head -n1 || true
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
summary() {
  local ct="${CT_ID:-}" ip="${CT_IP_ADDR:-}" port="$PORT"
  if [[ -z "$ct" ]] || ! pct status "$ct" &>/dev/null; then
    return 0
  fi
  [[ -n "$ip" ]] || ip=$(get_ct_ip "$ct")
  local sp; sp=$(get_ct_env "$ct" STORED_PORT || true)
  if ! $PORT_GIVEN && [[ -n "$sp" ]]; then port="$sp"; fi
  PORT="$port"

  local a_user a_pass version timezone api_token db_name db_user db_pass
  a_user=$(get_ct_env "$ct" STORED_USER || true); a_user="${a_user:-${ADMIN_USER:-admin}}"
  a_pass="${ADMIN_PASSWORD:-}"; [[ -n "$a_pass" ]] || a_pass=$(get_ct_env "$ct" STORED_PASSWORD || true)
  version="${RELEASE_TAG:-}"; [[ -n "$version" ]] || version=$(get_ct_env "$ct" STORED_VERSION || true)
  timezone=$(get_ct_env "$ct" STORED_TIMEZONE || true); timezone="${timezone:-${TIMEZONE:-Europe/Berlin}}"
  api_token=$(get_ct_env "$ct" STORED_API_TOKEN || true)
  db_name=$(get_ct_env "$ct" STORED_DB_NAME || true); db_name="${db_name:-${DB_NAME:-lifeos}}"
  db_user=$(get_ct_env "$ct" STORED_DB_USER || true); db_user="${db_user:-${DB_USER:-lifeos}}"
  db_pass=$(get_ct_env "$ct" STORED_DB_PASSWORD || true); db_pass="${db_pass:-${DB_PASSWORD:-}}"

  local storage_info="${CT_STORAGE:-}" rootfs_line disk_info="$CT_DISK"
  rootfs_line=$(pct config "$ct" 2>/dev/null | awk -F': ' '/^rootfs/ {print $2; exit}' || true)
  [[ -n "$storage_info" ]] || storage_info="${rootfs_line%%:*}"
  if [[ "$rootfs_line" =~ size=([0-9]+)G ]]; then disk_info="${BASH_REMATCH[1]}"; fi

  printf '\n'
  echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  ok "${APP_TITLE} ${version:+$version }ist bereit."
  echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  printf '  URL        : %shttp://%s:%s/%s\n' "${GREEN}" "$ip" "$port" "$NC"
  printf '  Hostname   : %s\n' "$CT_HOSTNAME"
  printf '  CTID       : %s\n' "$ct"
  printf '  Ressourcen : %s vCPU, %s MB RAM, %s GB Disk' "$CT_CORES" "$CT_MEMORY" "$disk_info"
  [[ -n "$storage_info" ]] && printf ' (%s)' "$storage_info"
  printf '\n'
  printf '  Zeitzone   : %s\n' "$timezone"
  printf '  API/MCP    : %s\n' "$( [[ -n "$api_token" ]] && echo "aktiviert" || echo "deaktiviert (--api-token setzt einen Bearer-Token)" )"
  printf '  Update     : %s -- --id %s --update\n' "$ONE_LINER" "$ct"
  printf '  Konsole    : pct enter %s\n' "$ct"

  printf '\n'
  echo -e "${CYAN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  echo -e "${CYAN}${BOLD}  🔐 ZUGANGSDATEN – direkt anmelden${NC}"
  echo -e "${CYAN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  printf '  Login-URL    : %shttp://%s:%s/%s\n' "${GREEN}" "$ip" "$port" "$NC"
  printf '  Benutzername : %s\n' "$a_user"
  printf '  Passwort     : %s\n' "${a_pass:-<gespeichert>}"
  printf '  Datenbank    : %s / %s\n' "$db_name" "${db_pass:-<gespeichert>}"
  if [[ -n "${CT_PASSWORD:-}" ]]; then
    printf '  Root (CT)    : %s (danach ändern!)\n' "$CT_PASSWORD"
  else
    printf '  Root (CT)    : nur bei Neuinstallation angezeigt\n'
  fi
  printf '  Credentials  : /root/lifeos.credentials (im Container, chmod 600)\n'
  echo -e "${CYAN}${BOLD}════════════════════════════════════════════════════════════${NC}"
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
  CURRENT_STAGE="Update"
  if ! pct status "$CT_ID" &>/dev/null; then
    die "Container ${CT_ID} existiert nicht (--id prüfen oder --status)."
  fi
  ensure_ct_running "$CT_ID"
  wait_for_ct_network "$CT_ID" || die "Container ${CT_ID} hat keine IP – Update abgebrochen."
  verify_ct_dns "$CT_ID" || true
  download_release

  local port="$PORT"
  if ! $PORT_GIVEN; then
    local sp; sp=$(get_ct_env "$CT_ID" STORED_PORT || true)
    [[ -n "$sp" ]] && port="$sp"
  fi
  run_inner_setup "$CT_ID" update "$CT_IP_ADDR" "$port"
  verify_installation "$CT_ID" "$CT_IP_ADDR" "$port"
  ok "Update abgeschlossen."
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  if [[ -z "$CT_ID" ]] || ! pct status "$CT_ID" &>/dev/null; then
    die "Kein LifeOS-Container gefunden (--id angeben oder Hostname '${CT_HOSTNAME}' prüfen)."
  fi
  local ip port version admin_user state code svc pad
  ip=$(get_ct_ip "$CT_ID")
  CT_IP_ADDR="$ip"
  port=$(get_ct_env "$CT_ID" STORED_PORT || true); port="${port:-$PORT}"
  PORT="$port"
  version=$(get_ct_env "$CT_ID" STORED_VERSION || true)
  RELEASE_TAG="${version:-}"
  admin_user=$(get_ct_env "$CT_ID" STORED_USER || true); admin_user="${admin_user:-admin}"
  ADMIN_USER="$admin_user"
  state=$(pct status "$CT_ID" 2>/dev/null || true)
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${ip}:${port}/login.php" 2>/dev/null || true)

  header "LifeOS-Status – Container ${CT_ID}"
  echo "  Container : ${state}"
  echo "  IP/Port   : ${ip:-unbekannt}:${port}"
  echo "  Version   : ${version:-unbekannt}"
  echo "  HTTP      : ${code:-000} (http://${ip:-<ip>}:${port}/login.php)"
  for svc in apache2 mariadb lifeos; do
    pad=$(printf '%*s' $((10 - ${#svc})) '')
    if pct exec "$CT_ID" -- systemctl is-active --quiet "$svc" 2>/dev/null; then
      echo "  ${svc}${pad} : active"
    else
      echo "  ${svc}${pad} : NICHT active"
    fi
  done
  summary
}

# ── Deinstallation ──────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Deinstallation"
  if [[ -z "$CT_ID" ]] || ! pct status "$CT_ID" &>/dev/null; then
    die "Kein LifeOS-Container gefunden (--id angeben)."
  fi
  if ! $ASSUME_YES; then
    if ! ask_yes_no "Container ${CT_ID} (${CT_HOSTNAME}) inkl. aller Daten wirklich löschen?" n; then
      info "Abgebrochen – nichts gelöscht."
      exit 0
    fi
  fi
  info "Stoppe und lösche Container ${CT_ID} ..."
  pct stop "$CT_ID" >/dev/null 2>&1 || true
  pct destroy "$CT_ID" --purge
  ok "Container ${CT_ID} wurde gelöscht."
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
  local prompt="$1" default="$2" __var="$3" answer=""
  if $ASSUME_YES; then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer
  else
    read -erp "${prompt}: " answer
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
  local prompt="$1" default="${2:-n}" answer=""
  if $ASSUME_YES; then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer
  answer="${answer:-$default}"
  [[ "$answer" =~ ^[jJyY]$ ]]
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  parse_args "$@"
  require_root

  case "$MODE" in
    update)
      CT_ID=$(resolve_ct_id)
      [[ -n "$CT_ID" ]] || die "Container ${CT_ID:-<angegebene ID>} existiert nicht – kein LifeOS-Container gefunden (--id prüfen oder --status)."
      update_script
      summary
      exit 0
      ;;
    status)
      CT_ID=$(resolve_ct_id)
      status_script
      exit 0
      ;;
    uninstall)
      CT_ID=$(resolve_ct_id)
      uninstall_script
      exit 0
      ;;
  esac

  # ── Installationsmodus ────────────────────────────────────────────────────
  if [[ -z "$CT_ID" ]]; then
    local existing
    existing=$(find_ct_id_by_hostname || true)
    if [[ -n "$existing" ]]; then
      if $FORCE; then
        warn "--force: bestehender Container ${existing} (${CT_HOSTNAME}) wird gelöscht (Datenverlust!)"
        pct stop "$existing" >/dev/null 2>&1 || true
        pct destroy "$existing" --purge
        CT_ID="$existing"
      else
        warn "Bestehender Container ${existing} mit Hostname '${CT_HOSTNAME}' gefunden."
        if ask_yes_no "Update von ${APP_TITLE} in ${existing} durchführen?" y; then
          CT_ID="$existing"
          update_script
          summary
          exit 0
        fi
        info "Kein Update gewünscht – beende."
        exit 0
      fi
    else
      CT_ID=$(find_free_id)
    fi
  fi

  if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
    if $FORCE && pct status "$CT_ID" &>/dev/null; then
      if [[ "$(pct config "$CT_ID" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2}')" != "$CT_HOSTNAME" ]]; then
        die "ID ${CT_ID} gehört nicht zu einem '${CT_HOSTNAME}'-Container – --force verweigert."
      fi
      warn "--force: bestehender Container ${CT_ID} wird gelöscht (Datenverlust!)"
      pct stop "$CT_ID" >/dev/null 2>&1 || true
      pct destroy "$CT_ID" --purge
    elif pct status "$CT_ID" &>/dev/null; then
      if [[ "$(pct config "$CT_ID" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2}')" != "$CT_HOSTNAME" ]]; then
        die "ID ${CT_ID} ist bereits von einem anderen Container belegt (nicht '${CT_HOSTNAME}'). Andere --id wählen."
      fi
      if ask_yes_no "Container ${CT_ID} existiert bereits – Update von ${APP_TITLE} durchführen?" y; then
        update_script
        summary
        exit 0
      fi
      die "ID ${CT_ID} ist bereits belegt. Andere --id wählen oder --update nutzen."
    else
      die "ID ${CT_ID} ist bereits belegt (VM). Andere --id wählen."
    fi
  fi
  validate_ctid_free "$CT_ID" || exit 1

  # Interaktive Abfragen nur für die Neuinstallation
  if ! $ASSUME_YES; then
    local input
    ask "Container-ID" "$CT_ID" input
    while ! validate_ctid_free "$input"; do
      ask "Container-ID" "$CT_ID" input
    done
    CT_ID="$input"
    ask "CPU-Kerne" "$CT_CORES" CT_CORES
    ask "RAM in MB" "$CT_MEMORY" CT_MEMORY
    ask "Disk in GB" "$CT_DISK" CT_DISK
    if ask_yes_no "Statische IP statt DHCP verwenden?" n; then
      ask "IP/CIDR (z. B. 10.120.1.50/24)" "" CT_IP
      ask "Gateway (z. B. 10.120.1.1)" "$CT_GATEWAY" CT_GATEWAY
    fi
    ask "Root-Passwort des Containers (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
  fi

  validate_config
  validate_ctid_free "$CT_ID" || exit 1

  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_pass 16)
  [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD=$(gen_pass 20)
  [[ -n "$DB_PASSWORD" ]] || DB_PASSWORD=$(gen_pass 24)
  if [[ "$API_TOKEN" == "auto" ]]; then
    API_TOKEN=$(openssl rand -hex 32 2>/dev/null || gen_pass 48)
  fi

  select_storage
  select_template
  download_release
  create_container
  verify_ct_started "$CT_ID"
  wait_for_ct_network "$CT_ID" || die "Container ${CT_ID} hat keine IP erhalten."
  verify_ct_dns "$CT_ID" || true

  run_inner_setup "$CT_ID" install "$CT_IP_ADDR" "$PORT"
  verify_installation "$CT_ID" "$CT_IP_ADDR" "$PORT"
  summary
}

main "$@"

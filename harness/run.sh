#!/usr/bin/env bash
# =============================================================================
#  LifeOS-Proxmox – Mock-Harness
#  Testet install/lifeos.sh end-to-end gegen gemockte Proxmox-Befehle (Fakebin).
#  - unshare -rm mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#  - pct/pvesh/pveam/pvesm/qm/curl/openssl/uname/sleep sind Mocks
#  - env -i verhindert Phils Profil-grep-Funktion
#  Usage: bash harness/run.sh   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/lifeos.sh"
FAKEBIN="$HERE/bin"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

WORK=$(mktemp -d /tmp/lifeos-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
  if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $WORK)"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT

PASS=0; FAIL=0; FAILED_CASES=()
ok_case() { PASS=$((PASS + 1)); echo "  ✔ $1"; }
fail_case() { FAIL=$((FAIL + 1)); FAILED_CASES+=("$1"); echo "  ✘ $1${2:+ – $2}"; }
section() { echo; echo "▶ $*"; }

assert_eq() { # actual expected label
  if [[ "$1" == "$2" ]]; then ok_case "$3"; else fail_case "$3" "erwartet '$2', erhalten '$1'"; fi
}
assert_contains() { # haystack needle label
  if grep -qF -- "$2" <<< "$1"; then ok_case "$3"; else fail_case "$3" "enthält nicht: $2"; fi
}
assert_not_contains() {
  if grep -qF -- "$2" <<< "$1"; then fail_case "$3" "enthält unerwartet: $2"; else ok_case "$3"; fi
}
assert_file_contains() { # file needle label
  if [[ -f "$1" ]] && grep -qF -- "$2" "$1"; then ok_case "$3"; else fail_case "$3" "Datei $1 enthält nicht: $2"; fi
}
assert_file_not_contains() { # file needle label
  if [[ -f "$1" ]] && grep -qF -- "$2" "$1"; then fail_case "$3" "Datei $1 enthält unerwartet: $2"; else ok_case "$3"; fi
}
assert_file_exists() { if [[ -f "$1" ]]; then ok_case "$2"; else fail_case "$2" "Datei fehlt: $1"; fi; }

new_state() { # name
  local st="$WORK/$1"
  rm -rf "$st"; mkdir -p "$st"
  echo "x86_64" > "$st/uname_m"
  echo "$st"
}

run_installer() { # state args...
  local st="$1"; shift
  OUT=$(unshare -rm env -i \
    PATH="$FAKEBIN:/usr/bin:/bin" \
    HOME=/root TERM=dumb LC_ALL=C \
    HARNESS_STATE="$st" HARNESS_VERSION="v2.0.0" \
    bash "$SCRIPT" "$@" 2>&1)
  RC=$?
}

arg_of() { # file key
  [[ -f "$1" ]] && sed -n "s/^$2=//p" "$1" | head -n1 || true
}
env_of() { # state KEY
  [[ -f "$1/inner_env.log" ]] && sed -n "s/^$2=//p" "$1/inner_env.log" | head -n1 || true
}

# =============================================================================
section "Statische Prüfungen"
# =============================================================================
if bash -n "$SCRIPT" 2>/tmp/lifeos-harness-bashn.err; then ok_case "bash -n Installer"; else fail_case "bash -n Installer" "$(cat /tmp/lifeos-harness-bashn.err)"; fi

INNER_EXTRACT="$WORK/inner-extracted.sh"
awk "/<<'INNEREOF'/{f=1;next} /^INNEREOF\$/{f=0} f" "$SCRIPT" > "$INNER_EXTRACT"
if [[ -s "$INNER_EXTRACT" ]] && bash -n "$INNER_EXTRACT" 2>/tmp/lifeos-harness-bashn2.err; then
  ok_case "bash -n In-Container-Script (extrahiert)"
else
  fail_case "bash -n In-Container-Script (extrahiert)" "$(cat /tmp/lifeos-harness-bashn2.err 2>/dev/null)"
fi

if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -S warning "$SCRIPT" >/tmp/lifeos-sc.out 2>&1; then ok_case "shellcheck Installer (-S warning)"; else fail_case "shellcheck Installer" "$(head -n 6 /tmp/lifeos-sc.out | tr '\n' ' ')"; fi
  if shellcheck -S warning "$INNER_EXTRACT" >/tmp/lifeos-sc2.out 2>&1; then ok_case "shellcheck In-Container-Script"; else fail_case "shellcheck In-Container-Script" "$(head -n 6 /tmp/lifeos-sc2.out | tr '\n' ' ')"; fi
fi

assert_file_contains "$INNER_EXTRACT" 'version_compare(PHP_VERSION, "8.3.0", ">=")' "Inner: PHP >= 8.3 Prüfung (Laravel 13)"
assert_file_contains "$INNER_EXTRACT" 'libapache2-mod-php' "Inner: Apache-PHP-Modul"
assert_file_contains "$INNER_EXTRACT" 'mariadb-server' "Inner: MariaDB"
assert_file_contains "$INNER_EXTRACT" 'unzip' "Inner: unzip für Release-ZIP"
assert_file_contains "$INNER_EXTRACT" 'AllowOverride All' "Inner: Apache AllowOverride"
assert_file_contains "$INNER_EXTRACT" 'DocumentRoot ${APP_DIR}/laravel/public' "Inner: DocumentRoot laravel/public"
assert_file_contains "$INNER_EXTRACT" 'Listen ${PORT}' "Inner: Apache-Port aus PORT"
assert_file_contains "$INNER_EXTRACT" 'a2enmod rewrite headers' "Inner: mod_rewrite/headers"
assert_file_contains "$INNER_EXTRACT" 'a2dissite 000-default' "Inner: Default-Site deaktiviert"
assert_file_contains "$INNER_EXTRACT" 'SHA-256 im Container weicht ab' "Inner: SHA-256-Kontrolle"
assert_file_contains "$INNER_EXTRACT" 'chmod 640 "$APP_DIR/config.php"' "Inner: config.php 640"
assert_file_contains "$INNER_EXTRACT" '.lifeos-files-' "Inner: privater Anhänge-Ordner"
assert_file_contains "$INNER_EXTRACT" 'life_os_db()' "Inner: Schema-/Bootstrap-Init über db.php"
assert_file_contains "$INNER_EXTRACT" 'systemctl stop apache2' "Inner: Apache-Stopp vor Update-Swap"
assert_file_contains "$INNER_EXTRACT" 'cp -a "$APP_DIR/config.php" "$STAGE/config.php"' "Inner: Update bewahrt config.php"
assert_file_contains "$INNER_EXTRACT" 'cp -a "$APP_DIR/laravel/storage" "$STAGE/laravel/storage"' "Inner: Update bewahrt laravel/storage"
assert_file_not_contains "$INNER_EXTRACT" 'php -m | grep -qix' "Inner: kein grep -q in php-m-Pipeline (SIGPIPE unter pipefail)"
assert_file_contains "$INNER_EXTRACT" 'php -m | grep -ix "$ext" >/dev/null' "Inner: Extensions-Check liest kompletten Output"
assert_file_not_contains "$SCRIPT" 'grep -qx "$CT_STORAGE"' "Host: kein grep -q in Storage-Pipeline"
assert_file_not_contains "$SCRIPT" '| grep -q running' "Host: kein grep -q in pct-status-Pipeline"
assert_file_contains "$INNER_EXTRACT" 'var_export($c, true)' "Inner: config.php per var_export (sicheres Escaping)"
assert_file_contains "$INNER_EXTRACT" 'api_allow_secret_notes' "Inner: API-Secret-Notes=false"
assert_file_contains "$INNER_EXTRACT" 'weather_location" => "Berlin"' "Inner: Wetter-Standard Berlin"
assert_file_contains "$INNER_EXTRACT" 'STORED_VERSION=' "Inner: Versions-Metadaten"
assert_file_contains "$SCRIPT" 'debian-13-standard_' "Host: Debian-13-Template"
assert_file_not_contains "$SCRIPT" 'debian-12-standard_' "Host: kein Debian-12 (PHP 8.2 zu alt)"
assert_file_contains "$SCRIPT" 'nesting=1,keyctl=1' "Host: nesting+keyctl"
assert_file_contains "$SCRIPT" '--unprivileged 1' "Host: unprivileged"
assert_file_contains "$SCRIPT" '--onboot 1' "Host: onboot"
assert_file_contains "$SCRIPT" 'SHA-256-Prüfung fehlgeschlagen' "Host: SHA-256-Prüfung"
assert_file_contains "$SCRIPT" 'lifeos-${RELEASE_TAG}.zip' "Host: Release-ZIP-Name"

# --help über bash -c (beide $0-Varianten)
HELP1=$(env -i PATH="$FAKEBIN:/usr/bin:/bin" bash -c "$(cat "$SCRIPT")" --help 2>&1); RC1=$?
assert_eq "$RC1" "0" "--help via bash -c (direkt) → Exit 0"
assert_contains "$HELP1" "LifeOS (Edi Life OS) – Proxmox-Installer" "--help zeigt Titel"
assert_contains "$HELP1" "--app-password" "--help zeigt --app-password"
assert_contains "$HELP1" "--api-token" "--help zeigt --api-token"
HELP2=$(env -i PATH="$FAKEBIN:/usr/bin:/bin" bash -c "$(cat "$SCRIPT")" -- --help 2>&1); RC2=$?
assert_eq "$RC2" "0" "--help via bash -c '-- --help' → Exit 0"

# =============================================================================
section "Argument-/Eingabe-Validierung"
# =============================================================================
st=$(new_state val)
run_installer "$st" --gibtsnicht; assert_eq "$RC" "1" "Unbekannte Option → Exit 1"; assert_contains "$OUT" "Unbekannte Option" "Unbekannte Option wird gemeldet"
run_installer "$st" --non-interactive --port 70000; assert_eq "$RC" "1" "Port 70000 → Exit 1"; assert_contains "$OUT" "Ungültiger Port" "Port-Fehlermeldung"
run_installer "$st" --non-interactive --port abc; assert_eq "$RC" "1" "Port abc → Exit 1"
run_installer "$st" --non-interactive --disk 5; assert_eq "$RC" "1" "Disk 5 GB → Exit 1"; assert_contains "$OUT" "Ungültige Disk-Größe" "Disk-Fehlermeldung"
run_installer "$st" --non-interactive --hostname "Bad_Name"; assert_eq "$RC" "1" "Ungültiger Hostname → Exit 1"
run_installer "$st" --non-interactive --cores 0; assert_eq "$RC" "1" "Cores 0 → Exit 1"
run_installer "$st" --non-interactive --memory 128; assert_eq "$RC" "1" "RAM 128 MB → Exit 1"
run_installer "$st" --non-interactive --gateway 10.0.0.1; assert_eq "$RC" "1" "Gateway ohne statische IP → Exit 1"
run_installer "$st" --non-interactive --ip 300.1.1.1/24; assert_eq "$RC" "1" "Ungültige IP → Exit 1"
run_installer "$st" --non-interactive --app-password short; assert_eq "$RC" "1" "Zu kurzes App-Passwort → Exit 1"
run_installer "$st" --non-interactive --app-password 'mit leer'; assert_eq "$RC" "1" "Leerzeichen im App-Passwort → Exit 1"
run_installer "$st" --non-interactive --app-password "quote'pass"; assert_eq "$RC" "1" "Quote im App-Passwort → Exit 1"
run_installer "$st" --non-interactive --user 'bad user'; assert_eq "$RC" "1" "Ungültiger LifeOS-User → Exit 1"
run_installer "$st" --non-interactive --db-name 'db-name'; assert_eq "$RC" "1" "Ungültiger DB-Name → Exit 1"
run_installer "$st" --non-interactive --db-user 'u-1'; assert_eq "$RC" "1" "Ungültiger DB-User → Exit 1"
run_installer "$st" --non-interactive --db-password short; assert_eq "$RC" "1" "Zu kurzes DB-Passwort → Exit 1"
run_installer "$st" --non-interactive --api-token short; assert_eq "$RC" "1" "Zu kurzer API-Token → Exit 1"
run_installer "$st" --non-interactive --timezone 'Europe/Berlin;rm'; assert_eq "$RC" "1" "Ungültige Zeitzone → Exit 1"
run_installer "$st" --non-interactive --version 'v2.0.0;x'; assert_eq "$RC" "1" "Ungültige Version → Exit 1"
run_installer "$st" --non-interactive --id 99; assert_eq "$RC" "1" "CT-ID 99 → Exit 1"
run_installer "$st" --non-interactive --id abc; assert_eq "$RC" "1" "CT-ID abc → Exit 1"
run_installer "$st" --non-interactive --root-password "ab cd"; assert_eq "$RC" "1" "Root-Passwort mit Leerzeichen → Exit 1"
run_installer "$st" --non-interactive --port; assert_eq "$RC" "1" "Option ohne Wert → Exit 1"; assert_contains "$OUT" "braucht einen Wert" "Fehlender Wert wird gemeldet"
assert_file_not_contains "$st/pct.log" "pct create" "Validierungsfehler erzeugen keinen Container"

# =============================================================================
section "Storage-Auswahl (Thin-Pool mit Reserve vor dir)"
# =============================================================================
st=$(new_state storage_thin)
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "Install mit Thin-Pool → Exit 0"
assert_eq "$(arg_of "$st/ct_create_args" rootfs)" "local-lvm:8" "Thin-Pool mit genug Reserve wird gewählt"
assert_contains "$OUT" "Storage automatisch gewählt: local-lvm" "Thin-Pool-Auswahl wird gemeldet"

st=$(new_state storage_reserve)
cat > "$st/pvesm_status" <<'OUT'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        58000000        13126168   81.57%
local-lvm     lvmthin     active       165195776       130983730        34212045   79.29%
OUT
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "Install bei knappem Thin-Pool → Exit 0"
assert_eq "$(arg_of "$st/ct_create_args" rootfs)" "local:8" "Thin-Reserve greift → dir-Storage local"
assert_contains "$OUT" "Thin-Pool hatte nicht genug Platz/Reserve" "Hinweis auf Reserve-Regel"

st=$(new_state storage_none)
cat > "$st/pvesm_status" <<'OUT'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        66000000         5126168   92.79%
local-lvm     lvmthin     active       165195776       130983730        34212045   79.29%
OUT
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Kein Storage mit genug Platz → Exit 1"
assert_contains "$OUT" "Kein Storage hat genug freien Platz" "Klare Fehlermeldung bei Platzmangel"
assert_file_not_contains "$st/pct.log" "pct create" "Kein CT bei Platzmangel"

st=$(new_state storage_explicit)
run_installer "$st" --non-interactive --storage local
assert_eq "$RC" "0" "Expliziter Storage → Exit 0"
assert_eq "$(arg_of "$st/ct_create_args" rootfs)" "local:8" "Expliziter Storage wird benutzt"
assert_contains "$OUT" "explizit vorgegeben" "Warnung bei explizitem Storage"

st=$(new_state storage_invalid)
run_installer "$st" --non-interactive --storage nope
assert_eq "$RC" "1" "Unbekannter Storage → Exit 1"
assert_contains "$OUT" "existiert nicht" "Unbekannter Storage wird gemeldet"

# =============================================================================
section "Template-Auswahl (zwingend Debian 13)"
# =============================================================================
st=$(new_state tpl_12only)
cat > "$st/pveam_list" <<'OUT'
local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst 124.10MB
OUT
echo 'system debian-12-standard_12.12-1_amd64.tar.zst' > "$st/pveam_avail"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Nur Debian 12 → Exit 1"
assert_contains "$OUT" "Kein Debian-13-Template" "Debian-12 wird abgelehnt (PHP 8.2 < 8.3)"

st=$(new_state tpl_download)
echo 'local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst 124.10MB' > "$st/pveam_list"
printf 'system          debian-13-standard_13.6-1_amd64.tar.zst\n' > "$st/pveam_avail"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Download in Mock nicht in Liste → Exit 1 (erwartet)"
# Mit Download-Simulation: pveam-Mock ergänzt Liste nicht; dafür prüfen, dass download aufgerufen wurde
assert_file_contains "$st/pveam.log" "download local debian-13-standard" "Fehlendes Debian-13-Template wird nachgeladen"

st=$(new_state tpl_arm)
echo "aarch64" > "$st/uname_m"
cat > "$st/pveam_list" <<'OUT'
local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst 130.00MB
OUT
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "arm64-Template auf aarch64 → Exit 0"
assert_contains "$OUT" "debian-13-standard_13.6-1_arm64" "Architektur-passendes Template gewählt"

st=$(new_state tpl_wrongarch)
echo "aarch64" > "$st/uname_m"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "amd64-Template auf aarch64 → Exit 1"

# =============================================================================
section "Release-Auflösung, Download und SHA-256"
# =============================================================================
st=$(new_state rel_latest)
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "Install mit Release-API → Exit 0"
assert_contains "$OUT" "Release v2.0.0 geladen, SHA-256 verifiziert" "Release v2.0.0 geladen und verifiziert"
assert_file_exists "$st/pushed_zip" "Release-ZIP in den Container gepusht"
assert_eq "$(head -c 20 "$st/pushed_zip")" "MOCKZIP-v2.0.0" "Gepushtes ZIP ist das Release-v2.0.0-Archiv"
assert_file_contains "$st/curl.log" "api.github.com/repos/edrisranjbar/lifeos/releases/latest" "GitHub-Release-API abgefragt"
assert_file_contains "$st/curl.log" "releases/download/v2.0.0/lifeos-v2.0.0.zip.sha256" "SHA-256-Datei geladen"

st=$(new_state rel_api_fail)
touch "$st/fail_release_api"
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "API nicht erreichbar → Fallback klappt"
assert_contains "$OUT" "Fallback v2.0.0" "Fallback-Version wird gemeldet"
assert_eq "$(env_of "$st" LIFEOS_VERSION)" "v2.0.0" "Fallback v2.0.0 an Inner übergeben"

st=$(new_state rel_pinned)
HARNESS_VERSION_SAVE="v2.0.0"
# --version ohne v: Normalisierung auf v2.0.0 (Mock bedient jeden Tag)
run_installer "$st" --non-interactive --version 2.0.0
assert_eq "$RC" "0" "--version 2.0.0 → Exit 0"
assert_eq "$(env_of "$st" LIFEOS_VERSION)" "v2.0.0" "--version 2.0.0 wird zu v2.0.0 normalisiert"
assert_contains "$OUT" "Release v2.0.0" "Normalisiertes Tag im Output"

st=$(new_state rel_sha_bad)
touch "$st/bad_sha"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Falsche SHA-256 → Exit 1"
assert_contains "$OUT" "SHA-256-Prüfung fehlgeschlagen" "SHA-256-Fehler wird gemeldet"
assert_file_not_contains "$st/pct.log" "pct create" "Kein CT bei SHA-256-Fehler"
assert_file_not_contains "$st/pct.log" "pct push" "Kein Push bei SHA-256-Fehler"

st=$(new_state rel_zip_fail)
touch "$st/fail_zip"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Release-ZIP nicht ladbar → Exit 1"
assert_contains "$OUT" "konnte nicht geladen werden" "Download-Fehler wird gemeldet"

# =============================================================================
section "Erstinstallation (Happy Path)"
# =============================================================================
st=$(new_state install)
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "Frischer Install → Exit 0"
assert_contains "$OUT" "LifeOS (Edi Life OS) v2.0.0 ist bereit" "Erfolgs-Summary mit Version"
assert_contains "$OUT" "http://10.0.0.77:8080/" "Summary zeigt URL mit CT-IP und Port"
assert_contains "$OUT" "Benutzername : admin" "Summary zeigt Default-Benutzer"
assert_contains "$OUT" "Passwort     : HarnessPass" "Summary zeigt generiertes Passwort"
assert_contains "$OUT" "API/MCP    : deaktiviert" "API ist standardmäßig deaktiviert"
assert_contains "$OUT" "Zeitzone   : Europe/Berlin" "Zeitzone Europe/Berlin"
assert_eq "$(arg_of "$st/ct_create_args" id)" "150" "Nächste freie ID 150 verwendet"
assert_eq "$(arg_of "$st/ct_create_args" hostname)" "lifeos" "Hostname lifeos"
assert_eq "$(arg_of "$st/ct_create_args" template)" "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst" "Debian-13-Template verwendet"
assert_eq "$(arg_of "$st/ct_create_args" unprivileged)" "1" "Container unprivileged"
assert_eq "$(arg_of "$st/ct_create_args" features)" "nesting=1,keyctl=1" "Features nesting=1,keyctl=1"
assert_eq "$(arg_of "$st/ct_create_args" onboot)" "1" "onboot: 1"
assert_eq "$(arg_of "$st/ct_create_args" start)" "1" "start: 1"
assert_eq "$(arg_of "$st/ct_create_args" cores)" "2" "Default 2 vCPU"
assert_eq "$(arg_of "$st/ct_create_args" memory)" "2048" "Default 2048 MB RAM"
assert_eq "$(arg_of "$st/ct_create_args" swap)" "1024" "Default 1024 MB Swap"
assert_eq "$(arg_of "$st/ct_create_args" rootfs)" "local-lvm:8" "Default 8 GB auf Thin-Pool"
assert_eq "$(arg_of "$st/ct_create_args" net0)" "name=eth0,bridge=vmbr0,ip=dhcp" "Default-Netz DHCP an vmbr0"
[[ -n "$(arg_of "$st/ct_create_args" password)" ]] && ok_case "Root-Passwort generiert" || fail_case "Root-Passwort generiert"
assert_contains "$OUT" "Container 150 erstellt" "Container-Erstellung gemeldet"
assert_file_exists "$st/pushed_inner.sh" "Inner-Script in Container gepusht"
assert_file_exists "$st/inner-run" "Inner-Script ausgeführt"
assert_eq "$(env_of "$st" LIFEOS_MODE)" "install" "Inner: Modus install"
assert_eq "$(env_of "$st" LIFEOS_PORT)" "8080" "Inner: Port 8080"
assert_eq "$(env_of "$st" LIFEOS_DIR)" "/opt/lifeos" "Inner: App-Verzeichnis /opt/lifeos"
assert_eq "$(env_of "$st" LIFEOS_VERSION)" "v2.0.0" "Inner: Version v2.0.0"
assert_eq "$(env_of "$st" LIFEOS_DB_NAME)" "lifeos" "Inner: DB lifeos"
assert_eq "$(env_of "$st" LIFEOS_DB_USER)" "lifeos" "Inner: DB-User lifeos"
assert_eq "$(env_of "$st" LIFEOS_ADMIN_USER)" "admin" "Inner: Admin-User admin"
assert_eq "$(env_of "$st" LIFEOS_TIMEZONE)" "Europe/Berlin" "Inner: Zeitzone Europe/Berlin"
[[ -n "$(env_of "$st" LIFEOS_DB_PASSWORD)" ]] && ok_case "Inner: DB-Passwort generiert" || fail_case "Inner: DB-Passwort generiert"
[[ -n "$(env_of "$st" LIFEOS_ADMIN_PASSWORD)" ]] && ok_case "Inner: App-Passwort generiert" || fail_case "Inner: App-Passwort generiert"
[[ -n "$(env_of "$st" LIFEOS_HOST_DNS)" ]] && ok_case "Inner: Host-DNS übergeben" || fail_case "Inner: Host-DNS übergeben"
[[ -n "$(env_of "$st" LIFEOS_ZIP_SHA)" ]] && ok_case "Inner: ZIP-SHA übergeben" || fail_case "Inner: ZIP-SHA übergeben"
assert_contains "$(cat "$st/pct_exec.log")" "systemctl is-active --quiet apache2" "Verifikation prüft apache2"
assert_contains "$(cat "$st/pct_exec.log")" "systemctl is-active --quiet mariadb" "Verifikation prüft mariadb"
assert_contains "$(cat "$st/pct_exec.log")" "systemctl is-active --quiet lifeos" "Verifikation prüft lifeos"
assert_contains "$(cat "$st/curl.log")" "http://10.0.0.77:8080/login.php" "HTTP-Check gegen /login.php"
assert_contains "$OUT" "Service lifeos ist aktiv" "Verifikation meldet lifeos aktiv"
assert_contains "$OUT" "Web-UI antwortet" "Verifikation meldet Web-UI OK"
assert_file_contains "$st/install_env" "STORED_VERSION='v2.0.0'" "Installations-Metadaten gespeichert"

# =============================================================================
section "Benutzerdefinierte Werte & Env-Variablen"
# =============================================================================
st=$(new_state custom)
run_installer "$st" --non-interactive \
  --id 139 --hostname mylife --cores 4 --memory 4096 --disk 12 --swap 512 \
  --port 8090 --user phil --app-password 'MySecret123!' \
  --db-name mydb --db-user myuser --db-password 'DbPass1234' \
  --api-token auto --timezone Europe/Vienna --version v2.0.0 \
  --ip 10.120.1.50/24 --gateway 10.120.1.1
assert_eq "$RC" "0" "Install mit allen Custom-Optionen → Exit 0"
assert_eq "$(arg_of "$st/ct_create_args" id)" "139" "Custom-ID 139"
assert_eq "$(arg_of "$st/ct_create_args" hostname)" "mylife" "Custom-Hostname"
assert_eq "$(arg_of "$st/ct_create_args" cores)" "4" "4 vCPU"
assert_eq "$(arg_of "$st/ct_create_args" memory)" "4096" "4096 MB RAM"
assert_eq "$(arg_of "$st/ct_create_args" swap)" "512" "512 MB Swap"
assert_eq "$(arg_of "$st/ct_create_args" rootfs)" "local-lvm:12" "12 GB Disk"
assert_eq "$(arg_of "$st/ct_create_args" net0)" "name=eth0,bridge=vmbr0,ip=10.120.1.50/24,gw=10.120.1.1" "Statische IP + Gateway"
assert_eq "$(env_of "$st" LIFEOS_PORT)" "8090" "Custom-Port 8090"
assert_eq "$(env_of "$st" LIFEOS_ADMIN_USER)" "phil" "Custom-User phil"
assert_eq "$(env_of "$st" LIFEOS_ADMIN_PASSWORD)" "MySecret123!" "Custom-App-Passwort"
assert_eq "$(env_of "$st" LIFEOS_DB_NAME)" "mydb" "Custom-DB-Name"
assert_eq "$(env_of "$st" LIFEOS_DB_USER)" "myuser" "Custom-DB-User"
assert_eq "$(env_of "$st" LIFEOS_DB_PASSWORD)" "DbPass1234" "Custom-DB-Passwort"
assert_eq "$(env_of "$st" LIFEOS_TIMEZONE)" "Europe/Vienna" "Custom-Zeitzone"
[[ "$(env_of "$st" LIFEOS_API_TOKEN)" =~ ^[A-Za-z0-9]{16,128}$ ]] && ok_case "API-Token auto generiert" || fail_case "API-Token auto generiert" "Wert: $(env_of "$st" LIFEOS_API_TOKEN)"
assert_contains "$OUT" "API/MCP    : aktiviert" "Summary meldet API aktiviert"
assert_contains "$OUT" "http://10.0.0.77:8090/" "Summary zeigt Custom-Port"
assert_contains "$OUT" "Benutzername : phil" "Summary zeigt Custom-User"

st=$(new_state envvars)
OUT=$(unshare -rm env -i PATH="$FAKEBIN:/usr/bin:/bin" HOME=/root TERM=dumb LC_ALL=C \
  HARNESS_STATE="$st" HARNESS_VERSION="v2.0.0" \
  CTID=160 CPU=3 RAM=1536 DISK=7 LIFEOS_PORT=8081 LIFEOS_USER=envuser \
  LIFEOS_PASSWORD='EnvPass1234' LIFEOS_DB_PASSWORD='EnvDbPass1234' \
  LIFEOS_API_TOKEN=abcdef1234567890abcdef LIFEOS_VERSION=v2.0.0 \
  bash "$SCRIPT" --non-interactive 2>&1); RC=$?
assert_eq "$RC" "0" "Install über Env-Variablen → Exit 0"
assert_eq "$(arg_of "$st/ct_create_args" id)" "160" "CTID aus Env"
assert_eq "$(arg_of "$st/ct_create_args" cores)" "3" "CPU aus Env"
assert_eq "$(arg_of "$st/ct_create_args" memory)" "1536" "RAM aus Env"
assert_eq "$(arg_of "$st/ct_create_args" rootfs)" "local-lvm:7" "DISK aus Env"
assert_eq "$(env_of "$st" LIFEOS_PORT)" "8081" "LIFEOS_PORT aus Env"
assert_eq "$(env_of "$st" LIFEOS_ADMIN_USER)" "envuser" "LIFEOS_USER aus Env"
assert_eq "$(env_of "$st" LIFEOS_API_TOKEN)" "abcdef1234567890abcdef" "LIFEOS_API_TOKEN aus Env"
assert_contains "$OUT" "API/MCP    : aktiviert" "API über Env aktiviert"

# =============================================================================
section "CT-ID, bestehende Container, Update/Status/Uninstall"
# =============================================================================
st=$(new_state occupied_other)
echo "150 running other" > "$st/ct_list"
run_installer "$st" --non-interactive --id 150
assert_eq "$RC" "1" "ID von fremdem Container → Exit 1"
assert_contains "$OUT" "anderen Container belegt" "Fremder Container wird nicht angefasst"
assert_file_not_contains "$st/pct.log" "pct destroy" "Fremder Container wird nicht gelöscht"

st=$(new_state occupied_lifeos_update)
echo "150 running lifeos" > "$st/ct_list"
cp /dev/null "$st/install_env" 2>/dev/null || true
cat > "$st/install_env" <<'ENV'
STORED_PORT='8080'
STORED_USER='admin'
STORED_PASSWORD='OldPass1234'
STORED_DB_NAME='lifeos'
STORED_DB_USER='lifeos'
STORED_DB_PASSWORD='OldDbPass1234'
STORED_API_TOKEN=''
STORED_TIMEZONE='Europe/Berlin'
STORED_VERSION='v1.2.0'
ENV
run_installer "$st" --non-interactive --id 150
assert_eq "$RC" "0" "Bestehender lifeos-CT + --id → Update (kein Neu-Install)"
assert_file_exists "$st/inner-run-update" "Update-Modus im Inner-Script"
assert_eq "$(env_of "$st" LIFEOS_MODE)" "update" "Inner: Modus update"
assert_file_not_contains "$st/pct.log" "pct create" "Kein neuer Container beim Update"
assert_file_contains "$st/install_env" "STORED_VERSION='v2.0.0'" "Version in Metadaten aktualisiert"
assert_contains "$OUT" "Update abgeschlossen" "Update-Erfolg gemeldet"
assert_contains "$OUT" "Passwort     : " "Summary zeigt gespeichertes Passwort"

st=$(new_state update_explicit)
# Erst installieren, dann --update
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "Basis-Install für Update-Test"
cp "$st/install_env" "$st/install_env.before"
rm -f "$st/pct.log"
run_installer "$st" --non-interactive --id 150 --update
assert_eq "$RC" "0" "--update --id 150 → Exit 0"
assert_file_exists "$st/inner-run-update" "--update nutzt Inner-Update"
assert_file_not_contains "$st/pct.log" "pct create" "--update legt keinen CT an"
assert_file_contains "$st/install_env" "STORED_USER='admin'" "Update erhält Benutzer"
assert_file_contains "$st/install_env" "STORED_PORT='8080'" "Update erhält Port"
assert_file_contains "$st/install_env" "STORED_VERSION='v2.0.0'" "Update schreibt Version"
assert_contains "$OUT" "Update abgeschlossen" "--update meldet Erfolg"
assert_file_contains "$st/curl.log" "releases/latest" "--update lädt Release-Liste"

st=$(new_state update_missing)
run_installer "$st" --non-interactive --update --id 150
assert_eq "$RC" "1" "--update ohne Container → Exit 1"
assert_contains "$OUT" "existiert nicht" "Fehlender Container wird gemeldet"

st=$(new_state update_by_hostname)
echo "150 running lifeos" > "$st/ct_list"
cat > "$st/install_env" <<'ENV'
STORED_PORT='8080'
STORED_USER='admin'
STORED_PASSWORD='OldPass1234'
STORED_DB_NAME='lifeos'
STORED_DB_USER='lifeos'
STORED_DB_PASSWORD='OldDbPass1234'
STORED_API_TOKEN=''
STORED_TIMEZONE='Europe/Berlin'
STORED_VERSION='v1.2.0'
ENV
run_installer "$st" --non-interactive --update
assert_eq "$RC" "0" "--update ohne --id findet CT per Hostname"
assert_file_exists "$st/inner-run-update" "Hostname-Auflösung → Update"

st=$(new_state force_recreate)
echo "150 running lifeos" > "$st/ct_list"
run_installer "$st" --non-interactive --id 150 --force
assert_eq "$RC" "0" "--force auf lifeos-CT → Exit 0"
assert_file_contains "$st/ct_destroyed_log" "destroyed 150" "--force löscht bestehenden Container"
assert_file_contains "$st/pct.log" "pct create 150" "--force legt Container neu an"

st=$(new_state force_wrong)
echo "150 running other" > "$st/ct_list"
run_installer "$st" --non-interactive --id 150 --force
assert_eq "$RC" "1" "--force auf fremden Container → verweigert"
assert_contains "$OUT" "--force verweigert" "Klare Meldung"

st=$(new_state status_test)
run_installer "$st" --non-interactive
run_installer "$st" --non-interactive --id 150 --status
assert_eq "$RC" "0" "--status --id 150 → Exit 0"
assert_contains "$OUT" "LifeOS-Status – Container 150" "Status-Überschrift"
assert_contains "$OUT" "Version   : v2.0.0" "Status zeigt Version"
assert_contains "$OUT" "HTTP      : 200" "Status zeigt HTTP 200"
assert_contains "$OUT" "apache2    : active" "Status zeigt apache2 active"
assert_contains "$OUT" "mariadb    : active" "Status zeigt mariadb active"
assert_contains "$OUT" "lifeos     : active" "Status zeigt lifeos active"
assert_contains "$OUT" "http://10.0.0.77:8080/" "Status zeigt URL"

st=$(new_state status_fail)
echo "150 running lifeos" > "$st/ct_list"
echo "apache2" > "$st/fail_service"
run_installer "$st" --non-interactive --id 150 --status
assert_eq "$RC" "0" "--status auch bei inaktivem Dienst → Exit 0"
assert_contains "$OUT" "apache2    : NICHT active" "Status meldet inaktiven Dienst"

st=$(new_state uninstall)
run_installer "$st" --non-interactive
run_installer "$st" --non-interactive --id 150 --uninstall --yes
assert_eq "$RC" "0" "--uninstall --yes → Exit 0"
assert_file_contains "$st/ct_destroyed_log" "destroyed 150" "CT 150 gelöscht"
assert_contains "$OUT" "wurde gelöscht" "Löschung gemeldet"

st=$(new_state uninstall_missing)
run_installer "$st" --non-interactive --uninstall --yes --id 150
assert_eq "$RC" "1" "--uninstall ohne CT → Exit 1"

# =============================================================================
section "DNS-Fallback und Fehlerketten"
# =============================================================================
st=$(new_state dns)
echo 1 > "$st/dnsfail"
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "DNS-Fallback → Install klappt"
assert_contains "$OUT" "DNS-Fallback aktiv" "DNS-Fallback gemeldet"
assert_file_contains "$st/pct_exec.log" "nameserver" "Fallback-Nameserver geschrieben"
assert_file_contains "$st/pct_exec.log" "no-dns" "DHCP-Hook installiert"

st=$(new_state fail_create)
touch "$st/fail_create"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "pct create schlägt fehl → Exit 1"
assert_contains "$OUT" "INSTALLATION FEHLGESCHLAGEN" "Fehlerbanner erscheint"
assert_contains "$OUT" "Phase     : Container-Erstellung" "Phase Container-Erstellung"
assert_contains "$OUT" "Exit-Code : 1" "Exit-Code 1 im Fehlerbericht"

st=$(new_state fail_inner)
touch "$st/fail_inner"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Inner-Setup schlägt fehl → Exit 1"
assert_contains "$OUT" "Phase     : App-Installation" "Phase App-Installation"
assert_contains "$OUT" "(mock-diagnose)" "Diagnose (systemctl/journalctl) bei Fehler"
assert_contains "$OUT" "Voller Trace" "Hinweis auf --debug"

st=$(new_state fail_verify)
echo 503 > "$st/login_code"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Login-Seite 503 → Verifikation Exit 1"
assert_contains "$OUT" "Phase     : Verifikation" "Phase Verifikation"
assert_contains "$OUT" "letzter HTTP-Code: 503" "HTTP-Code wird im Fehlerbericht genannt"

st=$(new_state fail_service)
echo "apache2" > "$st/fail_service"
run_installer "$st" --non-interactive
assert_eq "$RC" "1" "Inaktiver apache2 → Verifikation Exit 1"
assert_contains "$OUT" "Service apache2 ist NICHT aktiv" "Inaktiver Dienst wird benannt"

st=$(new_state stop_start)
echo "150 stopped lifeos" > "$st/ct_list"
cat > "$st/install_env" <<'ENV'
STORED_PORT='8080'
STORED_USER='admin'
STORED_PASSWORD='OldPass1234'
STORED_DB_NAME='lifeos'
STORED_DB_USER='lifeos'
STORED_DB_PASSWORD='OldDbPass1234'
STORED_API_TOKEN=''
STORED_TIMEZONE='Europe/Berlin'
STORED_VERSION='v1.2.0'
ENV
run_installer "$st" --non-interactive --id 150 --update
assert_eq "$RC" "0" "Update startet gestoppten CT → Exit 0"
assert_file_contains "$st/pct.log" "pct start 150" "Gestoppter CT wird gestartet"

# =============================================================================
echo
echo "════════════════════════════════════════════"
echo "  PASS: $PASS   FAIL: $FAIL"
if ((FAIL > 0)); then
  echo "  Fehlgeschlagen:"
  for c in "${FAILED_CASES[@]}"; do echo "   - $c"; done
  echo "════════════════════════════════════════════"
  exit 1
fi
echo "  ALLE CASES GRÜN"
echo "════════════════════════════════════════════"
exit 0

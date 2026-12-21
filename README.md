# LifeOS (Edi Life OS) auf Proxmox – Einzeiler-Installation (LXC nativ)

> Upstream-App (kein Teil dieses Repos): [`edrisranjbar/lifeos`](https://github.com/edrisranjbar/lifeos)
> (Self-hosted Life OS – Habits, Goals, Kanban, Finanzen, Fokus-Timer, Notizen, Growth, Kalender, MCP-Server; MIT, v2.0.0 mit Laravel 13)
> Dieses Repo enthält **nur den Proxmox-Installer**: ein Host-Script mit eingebettetem
> Gast-Setup, systemd-Unit und Mock-Harness. Die App läuft **nativ** im LXC (Apache 2 +
> PHP 8.4 + MariaDB) mit dem offiziellen Release-ZIP – kein Docker, kein Node-/Composer-Build.

## Einzeiler (auf dem Proxmox-Host als root)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen, mit `--`):

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)" \
  -- --non-interactive --id 139 --disk 6 --user admin
```

Weitere Beispiele:

```bash
# Update auf das neueste Upstream-Release (config.php, Daten, Anhänge bleiben)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)" -- --update --id 139
# Status / Deinstall
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)" -- --status --id 139
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh)" -- --uninstall --id 139 --yes
```

Optionen: `--id`, `--hostname`, `--storage`, `--disk`, `--cores`, `--memory`, `--swap`,
`--bridge`, `--ip`, `--gateway`, `--root-password`, `--port`, `--user`, `--app-password`,
`--db-name`, `--db-user`, `--db-password`, `--api-token` (`auto` = generieren; Default aus),
`--timezone`, `--version`, `--non-interactive`/`--yes`, `--update`, `--status`,
`--uninstall`, `--force`, `--debug`, `--help`. Alle Details: `install/lifeos.sh --help`.

| Eigenschaft | Wert |
|---|---|
| App / CT-Name | `lifeos` |
| Zweck | Self-hosted Life OS: Overview, Growth, Focus, Finance, Habittify, Todo, Kanban, Calendar, Goals, Notepad, Notes – plus optionaler MCP-Server |
| Tech-Stack | Laravel 13 (PHP 8.3+, hier PHP 8.4 aus Debian 13) + Vue-Frontend, Apache 2 (`mod_php`), MariaDB |
| Upstream-Release | offizielles `lifeos-v<tag>.zip` von GitHub Releases (Composer-Dependencies + gebaute Vue-Assets enthalten), SHA-256 geprüft |
| Web-UI | `http://<CT-IP>:8080/` (Apache `Listen 8080`, Anmeldung unter `/login.php`) |
| Standard-Ressourcen | 2 vCPU / 2048 MB RAM / 8 GB Disk (Minimum: 1 vCPU / 512 MB / 6 GB) |
| Template | Debian 13 (zwingend, PHP 8.4; Debian 12 mit PHP 8.2 wäre zu alt für Laravel 13) |
| CT-Features | `unprivileged: 1`, `nesting=1,keyctl=1`, `onboot: 1`, DHCP |
| Storage | automatisch: Thin-Pool mit 25 %/min. 5 GB Reserve, sonst `dir`/`lvm` mit genug Platz |
| Dienste | `apache2`, `mariadb`, `lifeos.service` (Boot-/Health-Check Oneshot) |
| API/MCP | standardmäßig deaktiviert; `--api-token auto` (oder Token) aktiviert den Bearer-Zugang |

## Was das Script macht

1. **Vorflug**: root/`pct`-Check, Storage-Auswahl mit Reserve-Regel, Debian-13-Template
   (lädt es bei Bedarf via `pveam`), nächste freie CT-ID (`pvesh get /cluster/nextid`).
2. **Release**: ermittelt das neueste Upstream-Release (`releases/latest`, Fallback `v2.0.0`),
   lädt `lifeos-v<tag>.zip` + `.sha256` und prüft die SHA-256 **auf dem Host** (und erneut im
   Container). Ein falscher Hash bricht vor `pct create` ab.
3. **Container**: `pct create` mit Hostname `lifeos`, unprivileged, `nesting=1,keyctl=1`,
   `onboot: 1`, Start, Warten auf IPv4, DNS-Prüfung mit Fallback-Hooks.
4. **Gast-Setup** (eingebettet, per `pct exec`): Apache 2 + `libapache2-mod-php` (PHP 8.4),
   PHP-Module (`pdo_mysql`, `mbstring`, `xml`, `curl`, `fileinfo`), MariaDB; legt Datenbank
   `lifeos` + Benutzer an.
5. **App**: entpackt das Release-ZIP nach `/opt/lifeos`, schreibt `config.php`
   (DB-Zugang, Bootstrap-Login, Zeitzone, Wetter Berlin, API-Token) mit `var_export` und
   `640 root:www-data`, `laravel/.env`, private Anhänge `/opt/.lifeos-files-<sha12>`
   (`700 www-data`), Rechte für `laravel/storage` + `bootstrap/cache`.
6. **Apache**: `Listen 8080`, DocumentRoot `/opt/lifeos/laravel/public`, `AllowOverride All`,
   `mod_rewrite`/`headers`, Default-Site aus.
7. **Datenbank**: initialisiert Schema + Bootstrap-Konto über `db.php` als `www-data`;
   danach antwortet `/login.php` mit HTTP 200.
8. **Verifikation**: `systemctl is-active apache2 mariadb lifeos` + HTTP-Check auf
   `/login.php` vom Host, Zusammenfassung mit URL, CT-ID, Login und Root-Passwort.

**Update** (`--update [--id N]`): lädt das gewünschte/neueste Release, entpackt in ein
Staging-Verzeichnis, übernimmt `config.php`, `laravel/storage` und `laravel/.env`,
tauscht den Baum sauber aus (keine alten Dateien), DB-Zugang wird aus `config.php` gelesen,
Schema-Migration läuft automatisch, Apache wird neu gestartet. Daten und Anhänge bleiben.
Das DB-Passwort wird dabei nicht zurückgesetzt, sondern aus `config.php` übernommen.

## Nach der Installation

- Web-UI: `http://<CT-IP>:8080/` → Anmeldung mit dem angezeigten Benutzer/Passwort.
- Zugangsdaten im Container: `/root/lifeos.credentials` (0600); Metadaten `/etc/lifeos/install.env` (0600).
- DB-Tabellen und der Bootstrap-Login werden beim ersten DB-Kontakt angelegt (erledigt das Setup bereits).
- Login-Passwort ändern: **Settings → Sign-in credentials**; weitere Konten: **Settings → Accounts**.
- Anhänge (Kanban-Dateien) liegen außerhalb des Web-Roots unter `/opt/.lifeos-files-<hash>`.
- MCP-Server (optional, Upstream): Node.js 22.9+ nötig, Token in `config.php` (`api_token`)
  bzw. mit `--api-token` bei der Installation setzen; Details in `mcp/README.md` des Upstream.
- Zeitzone/Wetter: Zeitzone per `--timezone` (Default `Europe/Berlin`); Wetter-Standard ist
  Berlin (52.52, 13.405) und steht in `config.php` (`weather_*`).

## Update / Status / Deinstall / Reboot-Test

```bash
# Update (idempotent; config.php, Daten und Anhänge bleiben erhalten)
...lifeos.sh" -- --update --id <ID>

# Status
...lifeos.sh" -- --status --id <ID>

# Deinstallieren (Container + alle Daten)
...lifeos.sh" -- --uninstall --id <ID> --yes

# Reboot-Test
pct reboot <ID>
pct exec <ID> -- systemctl is-active apache2 mariadb lifeos
curl -fsS -o /dev/null -w '%{http_code}\n' http://<CT-IP>:8080/login.php
```

## Tests

- **Mock-Harness** (`bash harness/run.sh`): **238/238 Checks grün** – statische Prüfungen
  (`bash -n`, `shellcheck`), Argument-Validierung, Storage-Reserve-Regel, Debian-13-Zwang,
  Release-Auflösung/SHA-256, Install-Happy-Path, Custom-Werte/Env-Variablen, CT-ID-Konflikte,
  Update/Status/Uninstall, DNS-Fallback, Fehlerketten.
- **UI-Mobile-Check** (`LIFEOS_URL=... LIFEOS_ADMIN_USER=... LIFEOS_ADMIN_PW=... python3 harness/ui_check.py`):
  Login-Seite + App nach echtem Login bei 320–430 px.
- **Live-Test auf Proxmox VE**: siehe unten (wird nach dem Lauf ausgefüllt).

## Live-Test-Nachweis

**Real auf Proxmox VE 9.1.1 getestet (2026-12-21, ProxSmartHome 10.120.1.11, Installer-Commit `276eb87`):**

- Frischer Install über den veröffentlichten One-Liner (`raw.githubusercontent.com/HatchetMan111/LifeOS-Proxmox/main/install/lifeos.sh`, SHA-256 gegen lokale Datei geprüft) → **Exit 0**
- CT **118** `lifeos` @ **10.120.1.216:8080** (DHCP), `unprivileged: 1`, `features: nesting=1,keyctl=1`, `onboot: 1`, Storage `local` (`6G`, Reserve-Regel: `local-lvm` hatte zu wenig Reserve)
- Template `debian-13-standard_13.6-1_amd64.tar.zst` (PHP 8.4.29, MariaDB 11.8.9), LifeOS **v2.0.0** (Release-ZIP SHA-256 `195397633306…` verifiziert)
- `systemctl is-active apache2 mariadb lifeos` = `active`; `GET /login.php` = **200** (Anmeldeseite); DB-Init `app_users: 1`
- **Reboot-Test** (`pct reboot 118`): Services wieder `active`, IP unverändert, HTTP **200**
- **Update-Test** (`--update --id 118` über denselben veröffentlichten One-Liner): **Exit 0**, `config.php`-SHA-256 vorher/nachher identisch (`34fa204b…`), `app_users` weiterhin `1`, Services + HTTP **200**
- **Status-Test** (`--status --id 118`): Version v2.0.0, HTTP 200, alle drei Services `active`, Ressourcen korrekt (6 GB Disk, `local`)
- **UI-Mobile-Check** (Playwright/Chromium, 320/360/375/390/414/430 px, Login + App nach echtem Login): 12/12 **OK** – kein horizontales Scrollen, `scrollWidth == innerWidth`, `scrollX == 0`, Login-Inputs 16 px; Anmeldung erfolgreich (`Edi Life OS · Overview`). Hinweis: Upstream-CSS setzt `overflow-x` nicht auf `clip` und `overscroll-behavior-x` nicht auf `none`; gemessen gibt es aber in keinem getesteten Breite einen Überlauf.
- Live-Instanz: CT 118 bleibt als laufende Instanz stehen; Zugangsdaten im Container unter `/root/lifeos.credentials` (0600).

## Sicherheitshinweis

- Der Container ist **unprivileged**; `nesting=1,keyctl=1` braucht MariaDB im LXC.
- `config.php` enthält DB- und Bootstrap-Credentials (`640 root:www-data`), nicht committen.
- Der HTTP-Port ist nur für das LAN gedacht. Für Internetzugang TLS-terminierenden
  Reverse-Proxy davorschalten und in `config.php` `trust_proxy` setzen (Upstream-Doku).
- `--api-token` aktiviert einen Bearer-Token mit Lese-/Schreibzugriff auf ein Konto –
  standardmäßig aus; Token geheim halten.
- Vor Updates/Änderungen Backup des CTs (Proxmox-Snapshot/VZDump) anlegen.

## Troubleshooting

- **Apache liefert 500/503**: `pct exec <ID> -- tail -n 50 /var/log/apache2/lifeos-error.log`
  und `pct exec <ID> -- ls -la /opt/lifeos/laravel/storage/logs`.
- **MariaDB startet nicht**: CT braucht `nesting=1` (setzt der Installer) – prüfen mit
  `pct config <ID> | grep features`.
- **Web-UI im CT erreichbar, aber nicht vom LAN**: `pct exec <ID> -- hostname -I` prüfen
  (DHCP kann nach Reboot wechseln) und Proxmox-Firewall kontrollieren.
- **PHP zu alt**: Debian-12-Template hat PHP 8.2 und wird vom Installer abgelehnt
  (LifeOS 2 braucht PHP ≥ 8.3). Immer das Debian-13-Template verwenden.
- **Upstream-Wechsel auf neues Release**: `--update` nutzt immer das neueste Release
  (`--version vX.Y.Z` pinnt); ein Release-ZIP mit fehlenden Dateien oder falschem Hash
  bricht ab, bevor der Container angefasst wird.

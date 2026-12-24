# Requirements & Compatibility Notes

This document summarizes the hardware, operating system, package, network, and coexistence requirements for **Soda-ExSIEM** (pinned to ExSIEM `2.1406.0`, commit `0a9542ae64926aa6c95dce5b72289daedfb8ed91`).

---

## 1. Hardware Requirements

| Resource | Minimum | Recommended | Lab / Multi-Service Host |
|---|---|---|---|
| **CPU** | 2 vCPUs | 4+ vCPUs | 4–8+ cores (shared hosts running Docker / AI) |
| **RAM** | 2 GB | 4 GB+ | 8 GB+ (PostgreSQL shared buffers + Node.js + ingest) |
| **Disk (`/`)** | 12 GB free | 40 GB+ free | 100 GB+ NVMe/SSD (installer uses ~10 GB + ~1 GB vulnerability feeds; PostgreSQL hot tier grows with log volume) |
| **Clock** | NTP-synced | `chrony` or `systemd-timesyncd` | Required for accurate log timestamps and TLS certificate validity |

---

## 2. Operating System Support

| Distribution | Status | Default PostgreSQL | Notes |
|---|---|---|---|
| **Ubuntu Server 24.04 LTS (`noble`)** | Primary baseline | PostgreSQL 16 | Reference target for Soda-ExSIEM |
| **Ubuntu Server 26.04 LTS (`resolute`)** | Verified | PostgreSQL 18 | Live-verified with ExSIEM `2.1406.0`: ships Node.js `v22.22.1` (`>= 22.20`), PostgreSQL 18 (`wal_compression = zstd`), and TimescaleDB (`timescaledb-2-postgresql-18`) |
| **Ubuntu Server 22.04 LTS (`jammy`)** | Supported | PostgreSQL 14 | Supported by upstream ExSIEM installer |

---

## 3. Software & Runtime Dependencies

### Installed by `scripts/10-harden-host.sh`
- `ufw` — host firewall (must be active before ExSIEM's installer runs)
- `unattended-upgrades` — daily automatic security patches
- `git`, `curl`, `openssl`, `ca-certificates`, `python3`, `netcat-openbsd`
- `gnupg` (recommended; enables AES-256 symmetric encryption in `scripts/60-backup-secrets.sh`)

### Installed / Configured by ExSIEM's `install.sh` (Standalone Mode)
- **Node.js `>= 22.20` + `npm` + `pm2`**: ExSIEM requires Node 22.20+ (OpenSSL 3.5 for post-quantum key exchange). If an older distro Node is present, the installer replaces it or installs Node 22 under `/opt/node22` and links `/usr/local/bin/node` and `/usr/local/bin/npm`.
- **PostgreSQL + `postgresql-contrib` + optional TimescaleDB**: Uses the host's `main` cluster (`/etc/postgresql/<major>/main`), tunes PostgreSQL memory/WAL settings, attempts `timescaledb-2-postgresql-<major>`, and creates ExSIEM's database and role.
- **Nginx**: Terminates HTTPS on `443/tcp` (with `80/tcp` redirecting to HTTPS) and reverse-proxies to ExSIEM on `127.0.0.1:5000`.
- **Systemd & Cron**: Installs `exsiem.service`, `exsiem-update.path`, `exsiem-apply-cert.path`, `/etc/cron.d/exsiem-backup` (02:00 daily), and `/etc/cron.hourly/exsiem-logrotate`.

---

## 4. Network & Port Matrix

| Port | Protocol | Binding | Access After `30-lockdown-firewall.sh` | Purpose |
|---|---|---|---|---|
| `22` | TCP | Host | `ADMIN_CIDRS` only | OpenSSH administration |
| `80` | TCP | Nginx | `ADMIN_CIDRS` only | HTTP → HTTPS redirect (and `/api/health`) |
| `443` | TCP | Nginx | `ADMIN_CIDRS` only | ExSIEM HTTPS web console |
| `5000` | TCP | `127.0.0.1` | Loopback only | ExSIEM Node.js backend |
| `5432` | TCP | `127.0.0.1` | Local only | PostgreSQL database |
| `5514` | UDP & TCP | ExSIEM | `SYSLOG_CIDRS` only | Syslog log intake |
| `5044` | TCP | ExSIEM | Closed (`SYSLOG_CIDRS` only if `ENABLE_BEATS=yes`) | Beats log intake |
| `11434` | TCP (optional) | Local / LAN | Loopback / LAN (outbound from ExSIEM) | Optional local Ollama AI endpoint (`AI_ENDPOINTS`) |

> [!WARNING]
> ExSIEM's upstream installer opens `Nginx Full` (`80`, `443`) and `5514/udp+tcp` to **Anywhere** whenever `ufw` is active. Always run `sudo bash scripts/30-lockdown-firewall.sh` immediately after every fresh install or upgrade.

---

## 5. Shared-Host & Homelab Coexistence Notes

A dedicated VM or host is strongly preferred so you can snapshot before upgrades. If you are deploying Soda-ExSIEM on a shared LAN development or homelab server, verify these five items first:

1. **Ports `80` and `443` must be free for Nginx.**
   - If another reverse proxy (Caddy, Traefik, Apache) already binds `80` or `443`, move that proxy to alternate ports (and disable automatic HTTP/HTTPS redirects in Caddy via `auto_https disable_redirects`) or route through a single reverse proxy.
2. **Existing PostgreSQL clusters are shared.**
   - ExSIEM uses the existing `main` cluster and tunes `postgresql.conf`. Keep `BACKUP_PG_BEFORE_INSTALL="yes"` in `config/soda-exsiem.conf` so `20-install-exsiem.sh` automatically runs `pg_dumpall` into `/var/backups/soda-exsiem/` before installation.
3. **Docker bypasses UFW by default.**
   - If Docker runs on the same server, published container ports (`0.0.0.0:PORT`) bypass UFW's `INPUT` chain. Bind Docker services to `127.0.0.1` and enforce a `DOCKER-USER` allowlist in `/etc/ufw/after.rules` and `/etc/ufw/after6.rules`.
4. **Static LAN IP recommended.**
   - Use a static IPv4 address (or router DHCP reservation) so `ADMIN_CIDRS`, syslog senders, TLS SANs (`TLS_SERVER_NAME`), and endpoint agents do not break on DHCP lease changes.
5. **Local AI integration (Ollama).**
   - To enable local AI alert analysis without cloud API keys, set `AI_ENDPOINTS="http://127.0.0.1:11434"` (or your LAN Ollama URL) in `config/soda-exsiem.conf`.
6. **Self-signed TLS trust for endpoint agents.**
   - When `TLS_MODE="self-signed"`, `20-install-exsiem.sh` (and `deploy-linux-agents.sh --local`) publishes the public certificate to `/var/lib/exsiem/agent-server-ca.crt` (mode `0644`) and sets `AGENT_SERVER_CA_FILE` in `/opt/exsiem/.env` so all generated Linux, Windows, and macOS installers automatically verify the server's self-signed certificate.

---

## 6. Secret & Backup Requirements

- **`/opt/exsiem/.env`** (mode `0600`) holds `FIELD_ENCRYPTION_KEY`, database credentials, and session secrets. **It cannot be regenerated.** Run `sudo bash scripts/60-backup-secrets.sh` right after install and store the encrypted `.tar.gz.gpg` archive off the server.
- Never commit `config/soda-exsiem.conf`, `.env`, private keys, or real log samples to Git.

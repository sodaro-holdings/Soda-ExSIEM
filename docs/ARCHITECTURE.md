# What runs where

One Ubuntu Server 24.04 LTS host, installed by ExSIEM's own `install.sh` in standalone mode with HTTPS.

| Port | Service | Who can reach it (after 30-lockdown-firewall.sh) |
|---|---|---|
| 22/tcp | SSH | `ADMIN_CIDRS` |
| 80/tcp | nginx, redirects to HTTPS | `ADMIN_CIDRS` |
| 443/tcp | nginx, the web console and agent intake | `ADMIN_CIDRS` (plus `AGENT_CIDRS` if set, and loopback `127.0.0.1` for the local agent) |
| 5000/tcp | ExSIEM app | 127.0.0.1 only (behind nginx) |
| 5514/udp+tcp | syslog intake | `SYSLOG_CIDRS` |
| 5044/tcp | Beats intake | closed unless `ENABLE_BEATS=yes`, then `SYSLOG_CIDRS` |
| 5432/tcp | PostgreSQL | local only |

| Path | What it is |
|---|---|
| `/opt/src/ExSIEM` | the pinned, root-owned clone the installer and local agent copy from |
| `/opt/exsiem` | the installed app; `.env` holds its secrets (mode 600) |
| `/opt/exsiem-agent` | optional local endpoint agent copied from `/opt/src/ExSIEM/agent`; `agent-config.json` is mode 600 |
| `/etc/systemd/system/exsiem-agent.service` | systemd unit for the local endpoint agent (runs `exsiem-boot.js`) |
| `/etc/exsiem/tls` | the HTTPS certificate and key |
| `/etc/exsiem/installer-ufw-rules` | the firewall rules ExSIEM's installer opened |
| `/etc/cron.d/exsiem-backup` | ExSIEM's nightly data backup |
| `/var/backups/exsiem` | state for ExSIEM's `exsiem-update` and `exsiem-rollback` helpers |
| `/var/log/exsiem-installer/install.log` | the install log (mode 600: it contains the database URL) |

Syslog senders with no Log Source in the console are accepted only from private and reserved address ranges by default. `STRICT_SYSLOG=yes` sets `SYSLOG_REQUIRE_SOURCE_MATCH=1`, so only registered Log Sources are accepted.

The local endpoint agent ships `journald` events, configured local log files, FIM changes, SCA compliance checks, rootcheck audits, persistence/identity diffs, live network and process-execution telemetry, credential-guard alerts, and self-protection events to `https://127.0.0.1/api/agents/logs` over loopback HTTPS, verified against the active server certificate's SHA-256 fingerprint. It does not open any listening ports (`enableSyslog: false`), and leaves `enableLiveQuery`, `enableActiveResponse`, and `enableRemoteUpgrade` off by default.

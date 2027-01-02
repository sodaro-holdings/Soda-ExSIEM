# Runbook

## First login
1. From an `ADMIN_CIDRS` address, open `https://<server>/register`. The browser warns about the self-signed certificate; check its SHA-256 fingerprint against the one `40-verify.sh` prints.
2. Get the one-time bootstrap token from the server's own log: `sudo journalctl -u exsiem | grep -A3 "FIRST-ADMIN BOOTSTRAP TOKEN"`.
3. Register the first admin. Turn on MFA or a passkey for it right away.

## Local endpoint agent (ship this host's logs to the local server)
1. In the ExSIEM console, open **Agents** and create either a one-use **Enrollment Token** (`exse_...`, recommended) or an **Agent API Key**.
2. Run `sudo bash scripts/45-install-local-agent.sh` and paste the token at the hidden prompt (or pass `--enroll-token <token>` / `EXSIEM_ENROLL_TOKEN`). Never save tokens or API keys in `config/soda-exsiem.conf`.
3. Verify the agent is enrolled, active, and pinned to the local TLS cert: `sudo bash scripts/40-verify.sh`.
4. Optional end-to-end log test: `sudo bash scripts/50-send-test-logs.sh --agent`, wait ~60s, and search **Log Search** for the printed `soda-exsiem-agent-test-...` marker.

## Daily
- `sudo bash scripts/40-verify.sh` after any change.
- Watch disk: `df -h /`. The hot tier lives in PostgreSQL on this disk.

## Upgrade ExSIEM
1. Read the new commits in ExSIEM's `CHANGELOG.md`.
2. Back up first: `sudo bash scripts/60-backup-secrets.sh`. Take a VM snapshot.
3. Put the new full commit SHA in `EXSIEM_REF` in `config/soda-exsiem.conf`.
4. `sudo bash scripts/20-install-exsiem.sh`. The installer upgrades in place and keeps the existing `.env`.
5. `sudo bash scripts/30-lockdown-firewall.sh` (the installer re-opens its broad rules).
6. If you use the local agent, re-run `sudo bash scripts/45-install-local-agent.sh` to copy the new pinned agent files while reusing the existing `apiKey`.
7. Run `sudo bash scripts/40-verify.sh`.
ExSIEM also installs `exsiem-update` and `exsiem-rollback`. Read their `--help` before using them; this project upgrades through the pinned clone instead, so you always know which code is running.

## Replace the self-signed certificate
Set `TLS_MODE="own"`, `TLS_CERT` and `TLS_KEY`, then re-run steps 20, 30, 45 (if the local agent is installed — it re-pins the new certificate fingerprint while keeping its `apiKey`) and 40. Remote endpoint agents that pinned the old certificate must be re-pointed.

## If something breaks
- `sudo journalctl -u exsiem -n 200`
- `sudo journalctl -u exsiem-agent -n 200` (if the local agent is installed)
- `sudo bash /opt/exsiem/tools/validate-install.sh` (add `--fix` only after reading what it reports)
- ExSIEM support: https://exsiem.com/support and https://github.com/ExSIEM/ExSIEM/issues

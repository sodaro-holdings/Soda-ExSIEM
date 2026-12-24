#!/usr/bin/env bash
# 00: check this Ubuntu Server can run ExSIEM. Changes nothing.
source "$(dirname "$0")/common.sh"
load_conf
fails=0
id=$(. /etc/os-release && echo "$ID"); ver=$(. /etc/os-release && echo "$VERSION_ID")
case "$id $ver" in
    "ubuntu 24.04") ok "Ubuntu $ver LTS (primary reference release)" ;;
    "ubuntu 26.04") ok "Ubuntu $ver LTS (verified with ExSIEM 2.1406.0 / PostgreSQL 18)" ;;
    "ubuntu 22.04") warn "Ubuntu $ver LTS is supported by ExSIEM; Soda-ExSIEM targets 24.04 / 26.04 LTS" ;;
    *) bad "This is $id $ver. Use Ubuntu Server 22.04, 24.04 or 26.04 LTS."; fails=$((fails+1)) ;;
esac
cpu=$(nproc); ram=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
disk=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
[[ $cpu -ge 2 ]] && ok "CPU: $cpu cores" || { bad "CPU: $cpu core (need 2+)"; fails=$((fails+1)); }
if   [[ $ram -ge 4000 ]]; then ok "RAM: ${ram} MB"
elif [[ $ram -ge 2000 ]]; then warn "RAM: ${ram} MB (works; 4 GB recommended)"
else bad "RAM: ${ram} MB (ExSIEM needs 2 GB minimum)"; fails=$((fails+1)); fi
if   [[ $disk -ge 40 ]]; then ok "Disk: ${disk} GB free on /"
elif [[ $disk -ge 12 ]]; then warn "Disk: ${disk} GB free (installer needs 10 GB plus ~1 GB of vulnerability data; logs grow from there)"
else bad "Disk: ${disk} GB free (need at least 12 GB)"; fails=$((fails+1)); fi
for p in 80 443 5000 5514; do
    if ss -Htuln "sport = :$p" | grep -q .; then warn "Port $p is already in use: $(ss -Htulnp "sport = :$p" | head -1)"; else ok "Port $p is free"; fi
done
if timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -qx yes; then ok "Clock is NTP-synchronized"; else warn "Clock is not NTP-synchronized (log timestamps and certificates depend on it)"; fi
for c in python3 git curl openssl gpg; do command -v "$c" >/dev/null && ok "$c found" || warn "$c missing (10-harden-host.sh installs required tools)"; done
if command -v pg_lsclusters >/dev/null 2>&1; then
    pg_clusters=$(pg_lsclusters -h 2>/dev/null | awk '{print $1 "/" $2 " (" $4 ")"}' | tr '\n' ' ')
    if [[ -n "$pg_clusters" ]]; then
        warn "Existing PostgreSQL cluster(s) detected: ${pg_clusters}— BACKUP_PG_BEFORE_INSTALL=${BACKUP_PG_BEFORE_INSTALL:-yes}"
    fi
fi
if systemctl is-active --quiet docker 2>/dev/null; then
    warn "Docker is active on this host: published container ports bypass UFW unless DOCKER-USER is restricted (see docs/REQUIREMENTS.md)"
fi
if command -v node >/dev/null 2>&1; then
    node_ver=$(node --version 2>/dev/null || echo "unknown")
    ok "Pre-installed Node.js detected: ${node_ver} (ExSIEM requires >= v22.20)"
fi
if [[ -n "${AI_ENDPOINTS:-}" ]]; then
    IFS=',' read -ra _eps <<< "$AI_ENDPOINTS"
    for ep in "${_eps[@]}"; do
        ep="${ep// /}"
        [[ -z "$ep" ]] && continue
        if curl -fsS --max-time 3 "$ep" >/dev/null 2>&1 || curl -fsS --max-time 3 "${ep%/}/api/tags" >/dev/null 2>&1; then
            ok "AI endpoint reachable: $ep"
        else
            warn "AI endpoint not reachable right now: $ep"
        fi
    done
fi
if [[ "$ADMIN_CIDRS" == "192.168.10.0/24" || "$SYSLOG_CIDRS" == "192.168.10.0/24" ]]; then warn "ADMIN_CIDRS / SYSLOG_CIDRS are still the example values in $CONF"; fi
if [[ -n "${SSH_CLIENT:-}" ]]; then
    me=${SSH_CLIENT%% *}
    if ip_in_cidrs "$me" $ADMIN_CIDRS; then ok "Your SSH address $me is inside ADMIN_CIDRS"; else bad "Your SSH address $me is NOT inside ADMIN_CIDRS: the firewall would lock you out"; fails=$((fails+1)); fi
fi
echo; [[ $fails -eq 0 ]] && ok "Preflight passed. Next: sudo bash scripts/10-harden-host.sh (or sudo bash scripts/install-all.sh)" || die "Preflight found $fails problem(s). Fix them first."

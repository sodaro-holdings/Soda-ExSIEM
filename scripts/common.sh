#!/usr/bin/env bash
# Shared helpers for the Soda-ExSIEM scripts. Sourced, never run directly.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOP="$(cd "$HERE/.." && pwd)"
CONF="${SODA_EXSIEM_CONF:-$TOP/config/soda-exsiem.conf}"
EXSIEM_DIR="/opt/exsiem"
EXSIEM_ENV="$EXSIEM_DIR/.env"
AGENT_DIR="/opt/exsiem-agent"
AGENT_CONFIG="$AGENT_DIR/agent-config.json"
AGENT_SERVICE="exsiem-agent"
UFW_MARKER="/etc/exsiem/installer-ufw-rules"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[0;32m[ OK ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
bad()  { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*"; }
die()  { bad "$*"; exit 1; }

need_root() { [[ $EUID -eq 0 ]] || die "Run as root: sudo bash $0"; }

load_conf() {
    [[ -f "$CONF" ]] || die "No $CONF. Copy config/soda-exsiem.conf.example to config/soda-exsiem.conf and edit it."
    # shellcheck source=/dev/null
    source "$CONF"
    : "${EXSIEM_REF:?set EXSIEM_REF}" "${EXSIEM_SRC:?set EXSIEM_SRC}" "${ADMIN_CIDRS:?set ADMIN_CIDRS}" "${SYSLOG_CIDRS:?set SYSLOG_CIDRS}"
    local c
    for c in $ADMIN_CIDRS $SYSLOG_CIDRS ${AGENT_CIDRS:-}; do valid_cidr "$c" || die "Not an IPv4 CIDR: $c"; done
    [[ "$EXSIEM_REF" =~ ^[0-9a-f]{40}$ ]] || die "EXSIEM_REF must be a full 40-character commit SHA, not a branch or tag"
}

active_tls_cert() {
    case "${TLS_MODE:-self-signed}" in
        own)         [[ -f /etc/exsiem/tls/server.crt ]] && { printf '%s\n' /etc/exsiem/tls/server.crt; return 0; } ;;
        self-signed) [[ -f /etc/exsiem/tls/selfsigned.crt ]] && { printf '%s\n' /etc/exsiem/tls/selfsigned.crt; return 0; } ;;
    esac
    local crt
    for crt in /etc/exsiem/tls/server.crt /etc/exsiem/tls/selfsigned.crt; do
        [[ -f "$crt" ]] && { printf '%s\n' "$crt"; return 0; }
    done
    return 1
}

cert_sha256_fp() {
    openssl x509 -in "$1" -noout -fingerprint -sha256 | sed 's/^.*=//; s/://g' | tr 'A-F' 'a-f'
}

valid_cidr() {
    python3 - "$1" <<'PY'
import ipaddress, sys
try:
    n = ipaddress.ip_network(sys.argv[1], strict=False)
    sys.exit(0 if n.version == 4 and "/" in sys.argv[1] else 1)
except ValueError:
    sys.exit(1)
PY
}

ip_in_cidrs() {  # ip_in_cidrs <ip> <cidr...>
    python3 - "$@" <<'PY'
import ipaddress, sys
ip = ipaddress.ip_address(sys.argv[1])
sys.exit(0 if any(ip in ipaddress.ip_network(c, strict=False) for c in sys.argv[2:]) else 1)
PY
}

set_env_kv() {  # set_env_kv KEY VALUE: edit /opt/exsiem/.env in place, keeping a dated copy
    local key="$1" val="$2"
    [[ -f "$EXSIEM_ENV" ]] || die "$EXSIEM_ENV not found. Is ExSIEM installed?"
    cp -p "$EXSIEM_ENV" "$EXSIEM_ENV.bak-$(date +%Y%m%d-%H%M%S)"
    if grep -q "^${key}=" "$EXSIEM_ENV"; then
        sed -i "s|^${key}=.*|${key}=${val}|" "$EXSIEM_ENV"
    else
        printf '%s=%s\n' "$key" "$val" >> "$EXSIEM_ENV"
    fi
}

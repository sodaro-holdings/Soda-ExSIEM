#!/usr/bin/env bash
# deploy-linux-agents.sh: Enroll this server (--local) and/or remote Linux hosts over SSH
# using an ExSIEM Fleet Enrollment Token (exse_...) or per-agent API key (exs_...).
#
# Usage:
#   EXSIEM_ENROLL_TOKEN="exse_..." sudo -E bash scripts/deploy-linux-agents.sh --local
#   EXSIEM_ENROLL_TOKEN="exse_..." bash scripts/deploy-linux-agents.sh --server https://192.168.10.5 user@192.168.10.20
#   EXSIEM_ENROLL_TOKEN="exse_..." bash scripts/deploy-linux-agents.sh --server https://192.168.10.5 --hosts-file hosts.txt
#
# Note: Only Linux/systemd hosts can be enrolled by this script.
# For Windows use ExSIEMAgent.exe/.msi/.ps1 and for macOS use ExSIEMAgent.pkg from the Agents UI.
# Network devices (routers, switches, VoIP, IoT) should forward Syslog to <server>:5514 (UDP/TCP).
source "$(dirname "$0")/common.sh"

TOKEN="${EXSIEM_ENROLL_TOKEN:-${EXSIEM_API_KEY:-}}"
SERVER_URL=""
DO_LOCAL="no"
HOSTS_FILE=""
TARGETS=()

usage() {
    cat <<'EOF'
Usage:
  EXSIEM_ENROLL_TOKEN="exse_..." sudo -E bash scripts/deploy-linux-agents.sh --local
  EXSIEM_ENROLL_TOKEN="exse_..." bash scripts/deploy-linux-agents.sh --server https://<exsiem-ip> [user@host ...]
  EXSIEM_ENROLL_TOKEN="exse_..." bash scripts/deploy-linux-agents.sh --server https://<exsiem-ip> --hosts-file hosts.txt

Options:
  --local                 Install the ExSIEM Linux agent on this local host (requires sudo/root)
  --server <https://...>  ExSIEM base URL reachable by remote hosts (default for --local: https://127.0.0.1)
  --hosts-file <path>     Newline-separated list of user@host entries (# comments ignored)
  --token <exse_...|exs_...> Fleet enrollment token (exse_...) or per-agent API key (exs_...)
  -h, --help              Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --local) DO_LOCAL="yes"; shift ;;
        --server) SERVER_URL="${2:?missing URL}"; shift 2 ;;
        --hosts-file) HOSTS_FILE="${2:?missing file}"; shift 2 ;;
        --token) TOKEN="${2:?missing token}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) die "Unknown option: $1" ;;
        *) TARGETS+=("$1"); shift ;;
    esac
done

[[ -n "$TOKEN" ]] || die "Set EXSIEM_ENROLL_TOKEN (exse_...) or EXSIEM_API_KEY (exs_...) from ExSIEM -> Agents."

CRED_ENV="EXSIEM_ENROLL_TOKEN"
if [[ "$TOKEN" == exs_* ]]; then
    CRED_ENV="EXSIEM_API_KEY"
    ok "Detected per-agent API key (exs_...)"
elif [[ "$TOKEN" == exse_* ]]; then
    CRED_ENV="EXSIEM_ENROLL_TOKEN"
    ok "Detected Fleet Enrollment Token (exse_...)"
else
    die "Invalid credential format: expected a Fleet Enrollment Token (exse_...) or per-agent API key (exs_...) from ExSIEM -> Agents."
fi

if [[ -n "$HOSTS_FILE" ]]; then
    [[ -f "$HOSTS_FILE" ]] || die "Hosts file not found: $HOSTS_FILE"
    while IFS= read -r line; do
        line="${line%%#*}"
        line="$(echo "$line" | xargs)"
        [[ -n "$line" ]] && TARGETS+=("$line")
    done < "$HOSTS_FILE"
fi

if [[ "$DO_LOCAL" == "no" && ${#TARGETS[@]} -eq 0 ]]; then
    usage
    die "Specify --local and/or at least one remote user@host target."
fi

if [[ "$DO_LOCAL" == "yes" ]]; then
    need_root
    # Ensure self-signed server cert is published for agent installers (AGENT_SERVER_CA_FILE)
    if [[ -f /etc/exsiem/tls/server.crt && -f "$EXSIEM_ENV" ]] && ! grep -q '^AGENT_SERVER_CA_FILE=' "$EXSIEM_ENV"; then
        say "Configuring AGENT_SERVER_CA_FILE so ExSIEM installers carry the self-signed certificate"
        install -d -m 0755 /var/lib/exsiem
        install -m 0644 /etc/exsiem/tls/server.crt /var/lib/exsiem/agent-server-ca.crt
        set_env_kv AGENT_SERVER_CA_FILE /var/lib/exsiem/agent-server-ca.crt
        systemctl restart exsiem
        for _ in $(seq 1 20); do
            curl -kfsS --max-time 2 https://127.0.0.1/api/health >/dev/null 2>&1 && break
            sleep 1
        done
        ok "ExSIEM restarted with AGENT_SERVER_CA_FILE=/var/lib/exsiem/agent-server-ca.crt"
    fi

    local_url="${SERVER_URL:-https://127.0.0.1}"
    local_url="${local_url%/}"
    say "Installing ExSIEM Linux agent locally from ${local_url}/install-agent.sh"
    tmp_script=$(mktemp /tmp/exsiem-install-agent.XXXXXX.sh)
    trap 'rm -f "$tmp_script"' EXIT
    curl -kfsSL "${local_url}/install-agent.sh" -o "$tmp_script"
    env "${CRED_ENV}=${TOKEN}" bash "$tmp_script"
    rm -f "$tmp_script"
    if systemctl is-active --quiet exsiem-agent 2>/dev/null; then
        ok "Local exsiem-agent.service is active"
    else
        warn "Check local agent status: systemctl status exsiem-agent"
    fi
fi

if [[ ${#TARGETS[@]} -gt 0 ]]; then
    [[ -n "$SERVER_URL" ]] || die "--server https://<exsiem-lan-ip> is required when deploying to remote hosts."
    [[ "$CRED_ENV" == "EXSIEM_ENROLL_TOKEN" ]] || die "Remote multi-host rollout requires a Fleet Enrollment Token (exse_...), not a per-agent API key (exs_...)."
    SERVER_URL="${SERVER_URL%/}"
    failed=0
    for target in "${TARGETS[@]}"; do
        say "Deploying ExSIEM Linux agent to ${target} (server: ${SERVER_URL})"
        if ssh -o BatchMode=no -o ConnectTimeout=10 "$target" \
            "curl -kfsSL '${SERVER_URL}/install-agent.sh' | EXSIEM_ENROLL_TOKEN='${TOKEN}' sudo -E bash"; then
            ok "Enrolled ${target}"
        else
            bad "Failed to enroll ${target}"
            failed=$((failed + 1))
        fi
    done
    [[ $failed -eq 0 ]] && ok "All remote Linux hosts enrolled." || die "${failed} remote host(s) failed."
fi

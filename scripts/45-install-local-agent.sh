#!/usr/bin/env bash
# 45: install the pinned ExSIEM endpoint agent on this host and report its logs to the local ExSIEM server.
# Copies agent files from the pinned clone ($EXSIEM_SRC/agent), pins the server's TLS certificate SHA-256
# fingerprint (never tlsInsecure), writes a mode-600 agent-config.json, and enables exsiem-agent.service.
#
# Usage:
#   sudo bash scripts/45-install-local-agent.sh [--enroll-token <token> | --api-key <key>]
#   (or pass EXSIEM_ENROLL_TOKEN / EXSIEM_API_KEY in the environment, or answer the hidden prompt;
#    re-running after an ExSIEM upgrade or certificate rotation preserves an existing apiKey.)
source "$(dirname "$0")/common.sh"
need_root; load_conf

enroll_token="${EXSIEM_ENROLL_TOKEN:-}"
api_key="${EXSIEM_API_KEY:-}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --enroll-token) [[ $# -ge 2 ]] || die "--enroll-token needs a value"; enroll_token="$2"; shift 2 ;;
        --api-key)      [[ $# -ge 2 ]] || die "--api-key needs a value"; api_key="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,9p' "$0" | sed 's/^# \?//'
            exit 0 ;;
        *) die "Unknown option: $1 (use --enroll-token <token> or --api-key <key>)" ;;
    esac
done
[[ -n "$enroll_token" && -n "$api_key" ]] && die "Pass either --enroll-token or --api-key, not both."

# 1. Confirm the local ExSIEM server is running and pinned to EXSIEM_REF.
for s in exsiem nginx; do
    systemctl is-active --quiet "$s" || die "Service $s is not running. Finish steps 20-40 first."
done
[[ -d "$EXSIEM_SRC/.git" ]] || die "Pinned clone not found at $EXSIEM_SRC. Run scripts/20-install-exsiem.sh first."
head=$(git -C "$EXSIEM_SRC" rev-parse HEAD)
[[ "$head" == "$EXSIEM_REF" ]] || die "Checked out $head in $EXSIEM_SRC, expected $EXSIEM_REF"
[[ -z "$(git -C "$EXSIEM_SRC" status --porcelain)" ]] || die "The clone at $EXSIEM_SRC has local changes. Inspect them before installing the agent."
[[ -f "$EXSIEM_SRC/agent/exsiem-boot.js" && -f "$EXSIEM_SRC/agent/exsiem-agent.js" ]] || die "Agent files missing in $EXSIEM_SRC/agent"
ok "Pinned agent source verified: $head (ExSIEM $(cat "$EXSIEM_SRC/VERSION" 2>/dev/null || echo '?'))"

# 2. Verify a root-owned Node.js runtime (no group/world writable hops along its path).
verify_root_only_path() {
    local p="$1" d owner perm
    [[ "$p" == /* && -f "$p" && -x "$p" ]] || return 1
    d="$p"
    while :; do
        owner=$(stat -c %U "$d") || return 1
        perm=$(stat -c %a "$d") || return 1
        [[ "$owner" == "root" ]] || return 1
        (( (8#$perm & 8#022) == 0 )) || return 1
        [[ "$d" == "/" ]] && break
        d=$(dirname "$d")
    done
}
NODE_BIN=$(readlink -f "$(command -v node 2>/dev/null || echo /usr/bin/node)")
verify_root_only_path "$NODE_BIN" || die "Node binary $NODE_BIN is missing or not strictly root-owned (non-writable by group/other)."
node_major=$("$NODE_BIN" -p 'process.versions.node.split(".")[0]')
[[ "$node_major" -ge 18 ]] || die "Node 18+ required, found $("$NODE_BIN" -v)"
ok "Runtime: $NODE_BIN ($("$NODE_BIN" -v))"

# 3. Resolve TLS trust for the local ExSIEM server (pin active leaf cert SHA-256; never tlsInsecure).
agent_url="${AGENT_URL:-https://127.0.0.1}"
agent_url="${agent_url%/}"
[[ "$agent_url" == https://* ]] || die "AGENT_URL must use https:// (got: $agent_url)"
server_ca_path="${AGENT_SERVER_CA_PATH:-}"
server_fp=""
tls_cert=""
if [[ -n "$server_ca_path" ]]; then
    [[ -f "$server_ca_path" ]] || die "AGENT_SERVER_CA_PATH not found: $server_ca_path"
    ok "TLS trust: CA bundle $server_ca_path"
else
    tls_cert=$(active_tls_cert) || die "No TLS certificate found under /etc/exsiem/tls/. Cannot pin server identity."
    server_fp=$(cert_sha256_fp "$tls_cert")
    [[ "$server_fp" =~ ^[0-9a-f]{64}$ ]] || die "Could not extract SHA-256 fingerprint from $tls_cert"
    ok "TLS trust: pinned $tls_cert ($server_fp)"
fi

# Verify HTTPS reachability on the configured local server URL.
if [[ -n "$server_ca_path" ]]; then
    curl -fsS --max-time 10 --cacert "$server_ca_path" "$agent_url/api/health" >/dev/null \
        || die "Could not reach $agent_url/api/health with CA $server_ca_path"
else
    # Loopback check: certificate fingerprint was read directly from /etc/exsiem/tls above.
    curl -kfsS --max-time 10 "$agent_url/api/health" >/dev/null \
        || die "Could not reach $agent_url/api/health"
fi
ok "Local ExSIEM server answered at $agent_url/api/health"

# 4. Resolve credential: flag/env -> preserved apiKey -> interactive hidden prompt.
existing_api_key=""
existing_signing_key=""
if [[ -f "$AGENT_CONFIG" ]]; then
    existing_api_key=$(python3 - "$AGENT_CONFIG" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    print(d.get("apiKey") or "")
except Exception:
    print("")
PY
)
    existing_signing_key=$(python3 - "$AGENT_CONFIG" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    print(d.get("serverSigningKey") or "")
except Exception:
    print("")
PY
)
fi

if [[ -z "$enroll_token" && -z "$api_key" ]]; then
    if [[ -n "$existing_api_key" ]]; then
        api_key="$existing_api_key"
        ok "Reusing existing agent apiKey from $AGENT_CONFIG"
    else
        echo
        say "Credential needed from the ExSIEM web console (Agents -> Enrollment Tokens or Agents -> Add Agent):"
        read -rsp "Paste an enrollment token (exse_...) or agent API key: " cred_input
        echo
        [[ -n "$cred_input" ]] || die "No enrollment token or API key supplied."
        if [[ "$cred_input" == exse_* ]]; then
            enroll_token="$cred_input"
        else
            api_key="$cred_input"
        fi
        unset cred_input
    fi
fi

# 5. Copy pinned agent runtime files from $EXSIEM_SRC/agent to /opt/exsiem-agent.
say "Installing pinned agent files into $AGENT_DIR"
install -d -m 0750 -o root -g root "$AGENT_DIR" "$AGENT_DIR/sca-policies"
copied=0
for src in "$EXSIEM_SRC"/agent/exsiem-*.js; do
    base=$(basename "$src")
    [[ "$base" == "exsiem-agent-sea.js" ]] && continue
    install -m 0644 -o root -g root "$src" "$AGENT_DIR/$base"
    copied=$((copied + 1))
done
[[ $copied -gt 0 ]] || die "No agent JS files copied from $EXSIEM_SRC/agent"
if [[ -f "$EXSIEM_SRC/agent/sca-policies/linux-baseline.json" ]]; then
    install -m 0644 -o root -g root "$EXSIEM_SRC/agent/sca-policies/linux-baseline.json" "$AGENT_DIR/sca-policies/linux-baseline.json"
fi
printf '%s\n' "$EXSIEM_REF" > "$AGENT_DIR/.soda-exsiem-ref"
chmod 0644 "$AGENT_DIR/.soda-exsiem-ref"
ok "Copied $copied pinned agent runtime files"

# 6. Write mode-600 agent-config.json (secrets passed via environment, never argv).
say "Writing $AGENT_CONFIG (mode 600, root-only)"
umask 077
AGENT_CFG_OUT="$AGENT_CONFIG" \
AGENT_CFG_URL="$agent_url" \
AGENT_CFG_API_KEY="$api_key" \
AGENT_CFG_ENROLL_TOKEN="$enroll_token" \
AGENT_CFG_SIGNING_KEY="$existing_signing_key" \
AGENT_CFG_HOSTNAME="${AGENT_HOSTNAME:-$(hostname)}" \
AGENT_CFG_INTERVAL="${AGENT_INTERVAL:-30}" \
AGENT_CFG_SERVER_FP="$server_fp" \
AGENT_CFG_SERVER_CA="$server_ca_path" \
AGENT_CFG_TLS_CERT="$tls_cert" \
AGENT_CFG_EXSIEM_ENV="$EXSIEM_ENV" \
AGENT_CFG_LOG_SOURCES="${AGENT_LOG_SOURCES:-/var/log/auth.log /var/log/syslog /var/log/nginx/access.log /var/log/nginx/error.log}" \
AGENT_CFG_OS_LOG="${AGENT_ENABLE_OS_LOG:-yes}" \
AGENT_CFG_FIM="${AGENT_ENABLE_FIM:-yes}" \
AGENT_CFG_PROC="${AGENT_ENABLE_PROCESS_MONITOR:-yes}" \
AGENT_CFG_PROC_EXEC="${AGENT_ENABLE_PROCESS_EXEC:-yes}" \
AGENT_CFG_SCA="${AGENT_ENABLE_SCA:-yes}" \
AGENT_CFG_ROOTCHECK="${AGENT_ENABLE_ROOTCHECK:-yes}" \
AGENT_CFG_PERSISTENCE="${AGENT_ENABLE_PERSISTENCE:-yes}" \
AGENT_CFG_IDENTITY="${AGENT_ENABLE_IDENTITY:-yes}" \
AGENT_CFG_NETMON="${AGENT_ENABLE_NETWORK_MONITOR:-yes}" \
AGENT_CFG_CREDGUARD="${AGENT_ENABLE_CREDENTIAL_GUARD:-yes}" \
AGENT_CFG_SELFPROTECT="${AGENT_ENABLE_SELF_PROTECTION:-yes}" \
AGENT_CFG_LIVE_QUERY="${AGENT_ENABLE_LIVE_QUERY:-no}" \
AGENT_CFG_ACTIVE_RESP="${AGENT_ENABLE_ACTIVE_RESPONSE:-no}" \
AGENT_CFG_REMOTE_UPGRADE="${AGENT_ENABLE_REMOTE_UPGRADE:-no}" \
python3 - <<'PY'
import json, os

def yes(name, default=False):
    val = os.environ.get(name, "").strip().lower()
    if not val:
        return default
    return val in ("yes", "true", "1", "on")

out_path = os.environ["AGENT_CFG_OUT"]
cfg = {
    "url": os.environ["AGENT_CFG_URL"],
    "hostname": os.environ["AGENT_CFG_HOSTNAME"],
    "intervalSecs": max(10, int(os.environ.get("AGENT_CFG_INTERVAL", "30"))),
}

if os.environ.get("AGENT_CFG_API_KEY"):
    cfg["apiKey"] = os.environ["AGENT_CFG_API_KEY"]
elif os.environ.get("AGENT_CFG_ENROLL_TOKEN"):
    cfg["enrollToken"] = os.environ["AGENT_CFG_ENROLL_TOKEN"]

if os.environ.get("AGENT_CFG_SIGNING_KEY"):
    cfg["serverSigningKey"] = os.environ["AGENT_CFG_SIGNING_KEY"]

if os.environ.get("AGENT_CFG_SERVER_CA"):
    cfg["tlsVerify"] = True
    cfg["serverCaPath"] = os.environ["AGENT_CFG_SERVER_CA"]
else:
    cfg["tlsVerify"] = False
    cfg["serverFingerprint"] = os.environ["AGENT_CFG_SERVER_FP"]
cfg["tlsInsecure"] = False

raw_sources = os.environ.get("AGENT_CFG_LOG_SOURCES", "").split()
log_sources = [p for p in raw_sources if os.path.isfile(p)]
cfg["logSources"] = log_sources

cfg["enableSyslog"] = False
cfg["enableOsLog"] = yes("AGENT_CFG_OS_LOG", True)
cfg["enableProcessMonitor"] = yes("AGENT_CFG_PROC", True)
cfg["enableProcessExec"] = yes("AGENT_CFG_PROC_EXEC", True)
cfg["enableFim"] = yes("AGENT_CFG_FIM", True)
cfg["enableSca"] = yes("AGENT_CFG_SCA", True)
cfg["enableRootcheck"] = yes("AGENT_CFG_ROOTCHECK", True)
cfg["enablePersistence"] = yes("AGENT_CFG_PERSISTENCE", True)
cfg["enableIdentity"] = yes("AGENT_CFG_IDENTITY", True)
cfg["enableNetworkMonitor"] = yes("AGENT_CFG_NETMON", True)
cfg["enableCredentialGuard"] = yes("AGENT_CFG_CREDGUARD", True)

default_fim = [
    "/etc/passwd", "/etc/shadow", "/etc/sudoers", "/etc/group",
    "/etc/hosts", "/etc/crontab", "/etc/ssh/sshd_config",
    os.environ.get("AGENT_CFG_EXSIEM_ENV", ""),
    os.environ.get("AGENT_CFG_TLS_CERT", ""),
]
cfg["fimPaths"] = [p for p in dict.fromkeys(default_fim) if p and os.path.isfile(p)]

cfg["enableSelfProtection"] = yes("AGENT_CFG_SELFPROTECT", True)
cfg["enableLiveQuery"] = yes("AGENT_CFG_LIVE_QUERY", False)
cfg["enableActiveResponse"] = yes("AGENT_CFG_ACTIVE_RESP", False)
cfg["enableRemoteUpgrade"] = yes("AGENT_CFG_REMOTE_UPGRADE", False)
cfg["enableAutoUpgrade"] = False

tmp_path = f"{out_path}.tmp"
fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
os.chmod(tmp_path, 0o600)
os.replace(tmp_path, out_path)
PY
chown root:root "$AGENT_CONFIG"
chmod 0600 "$AGENT_CONFIG"
# Clear any cached runtime overlay so updated settings in soda-exsiem.conf take effect
# immediately on restart (central console overrides, if any, are re-pulled automatically).
rm -f "$AGENT_DIR/agent-runtime-config.json"
ok "Wrote $AGENT_CONFIG (tlsVerify=$([[ -n "$server_ca_path" ]] && echo true || echo "pinned-sha256"), osLog=${AGENT_ENABLE_OS_LOG:-yes}, fim=${AGENT_ENABLE_FIM:-yes}, sca=${AGENT_ENABLE_SCA:-yes}, rootcheck=${AGENT_ENABLE_ROOTCHECK:-yes}, persist=${AGENT_ENABLE_PERSISTENCE:-yes}, identity=${AGENT_ENABLE_IDENTITY:-yes}, netmon=${AGENT_ENABLE_NETWORK_MONITOR:-yes}, procExec=${AGENT_ENABLE_PROCESS_EXEC:-yes}, credGuard=${AGENT_ENABLE_CREDENTIAL_GUARD:-yes}, activeResponse=${AGENT_ENABLE_ACTIVE_RESPONSE:-no}, remoteUpgrade=${AGENT_ENABLE_REMOTE_UPGRADE:-no})"

# Seed the journald cursor on first install so exsiem-oslog.js starts with --after-cursor
# instead of --since "now" (which returns zero rows and leaves the cursor unset).
if [[ "${AGENT_ENABLE_OS_LOG:-yes}" == "yes" && ! -f "$AGENT_DIR/agent-oslog-state.json" ]] && command -v journalctl >/dev/null 2>&1; then
    jcursor=$(journalctl -n 1 --show-cursor --no-pager -q 2>/dev/null | sed -n 's/^-- cursor: //p' | tail -n 1)
    if [[ "$jcursor" =~ ^[A-Za-z0-9\;:=_/+.-]+$ ]]; then
        JCURSOR="$jcursor" OSLOG_STATE="$AGENT_DIR/agent-oslog-state.json" python3 - <<'PY'
import json, os
out = os.environ["OSLOG_STATE"]
cur = os.environ["JCURSOR"]
fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump({"cursor": cur, "unitCursor": cur, "macSinceMs": None}, f)
PY
        chown root:root "$AGENT_DIR/agent-oslog-state.json"
        chmod 0600 "$AGENT_DIR/agent-oslog-state.json"
        ok "Seeded journald cursor in $AGENT_DIR/agent-oslog-state.json"
    fi
fi

# 7. Write and enable the systemd unit.
say "Configuring /etc/systemd/system/${AGENT_SERVICE}.service"
cat > "/etc/systemd/system/${AGENT_SERVICE}.service" <<EOF
[Unit]
Description=ExSIEM Endpoint Agent (Soda-ExSIEM local host)
After=network-online.target exsiem.service nginx.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${AGENT_DIR}
ExecStart=${NODE_BIN} ${AGENT_DIR}/exsiem-boot.js
Restart=always
RestartSec=10
UMask=0077
ProtectHome=read-only
PrivateTmp=yes
ProtectKernelModules=yes

[Install]
WantedBy=multi-user.target
EOF
chmod 0644 "/etc/systemd/system/${AGENT_SERVICE}.service"

systemctl daemon-reload
systemctl enable "$AGENT_SERVICE" >/dev/null
systemctl restart "$AGENT_SERVICE"

waited=0
state=""
while [[ $waited -lt 15 ]]; do
    state=$(systemctl is-active "$AGENT_SERVICE" 2>/dev/null || true)
    [[ "$state" == "active" ]] && break
    sleep 1
    waited=$((waited + 1))
done
[[ "$state" == "active" ]] || die "$AGENT_SERVICE is not running (state: ${state:-unknown}). Check: journalctl -u $AGENT_SERVICE -n 50"
ok "Service $AGENT_SERVICE is active (running)"

if [[ -n "$enroll_token" ]]; then
    say "Waiting for enrollment token exchange with $agent_url"
    enrolled=no
    for _ in $(seq 1 15); do
        if python3 - "$AGENT_CONFIG" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
sys.exit(0 if d.get("apiKey") and not d.get("enrollToken") else 1)
PY
        then
            enrolled=yes
            break
        fi
        sleep 1
    done
    if [[ "$enrolled" == "yes" ]]; then
        ok "Agent enrolled and persisted its own unique apiKey to $AGENT_CONFIG"
    else
        warn "Enrollment has not completed yet. Check: journalctl -u $AGENT_SERVICE -n 30"
    fi
fi

echo
ok "Local ExSIEM agent installed and reporting to $agent_url."
echo "Next: sudo bash scripts/40-verify.sh"
echo "Optional test event: sudo bash scripts/50-send-test-logs.sh --agent"

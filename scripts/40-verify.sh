#!/usr/bin/env bash
# 40: check the install is up, private and matches this project's settings. Changes nothing.
source "$(dirname "$0")/common.sh"
need_root; load_conf
fails=0
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fails=$((fails+1)); fi; }
for s in exsiem nginx postgresql; do check "service $s is running" "systemctl is-active --quiet $s"; done
check "app answers on loopback (127.0.0.1:5000/api/health)" "curl -fsS --max-time 10 http://127.0.0.1:5000/api/health"
check "nginx serves HTTPS (https://127.0.0.1/api/health)" "curl -kfsS --max-time 10 https://127.0.0.1/api/health"
if ss -Htln 'sport = :5000' | awk '{print $4}' | grep -qv '^127\.0\.0\.1:'; then bad "port 5000 listens beyond 127.0.0.1"; fails=$((fails+1)); else ok "port 5000 is loopback only"; fi
check "$EXSIEM_ENV is mode 600" "[[ \$(stat -c %a $EXSIEM_ENV) == 600 ]]"
check "nightly ExSIEM backup is scheduled (/etc/cron.d/exsiem-backup)" "test -f /etc/cron.d/exsiem-backup"
check "pinned commit is checked out in $EXSIEM_SRC" "[[ \$(git -C $EXSIEM_SRC rev-parse HEAD) == $EXSIEM_REF ]]"
open=$(ufw status | awk '/ALLOW/ && /Anywhere/ && ($1 ~ /^(80|443|5000|5044|5514)/ || /Nginx/)')
if [[ -n "$open" ]]; then bad "firewall rules still open to Anywhere (run 30-lockdown-firewall.sh):"; echo "$open"; fails=$((fails+1)); else ok "no SIEM port is open to Anywhere"; fi
for crt in /etc/exsiem/tls/selfsigned.crt /etc/exsiem/tls/server.crt; do
    [[ -f "$crt" ]] || continue
    echo "  certificate $crt: $(openssl x509 -in "$crt" -noout -enddate) | $(openssl x509 -in "$crt" -noout -fingerprint -sha256)"
done
if [[ -f "/etc/systemd/system/${AGENT_SERVICE}.service" || -f "$AGENT_CONFIG" ]]; then
    say "Local ExSIEM agent checks:"
    check "service $AGENT_SERVICE is running" "systemctl is-active --quiet $AGENT_SERVICE"
    check "service $AGENT_SERVICE is enabled at boot" "systemctl is-enabled --quiet $AGENT_SERVICE"
    check "$AGENT_CONFIG is mode 600 and root-owned" "[[ \$(stat -c '%a %U:%G' $AGENT_CONFIG) == '600 root:root' ]]"
    expected_fp=""
    if tls_crt=$(active_tls_cert 2>/dev/null); then
        expected_fp=$(cert_sha256_fp "$tls_crt")
    fi
    if python3 - "$AGENT_CONFIG" "$expected_fp" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
expected_fp = sys.argv[2]
if cfg.get("tlsInsecure"):
    print("tlsInsecure is enabled", file=sys.stderr); sys.exit(1)
url = str(cfg.get("url") or "")
if not url.startswith("https://"):
    print(f"agent url is not https: {url}", file=sys.stderr); sys.exit(1)
fp = str(cfg.get("serverFingerprint") or "").replace("sha256:", "").replace(":", "").strip().lower()
ca = cfg.get("serverCaPath")
if not fp and not ca and not cfg.get("tlsVerify"):
    print("no TLS verification configured", file=sys.stderr); sys.exit(1)
if fp and expected_fp and fp != expected_fp:
    print(f"serverFingerprint {fp[:16]}... does not match active cert {expected_fp[:16]}... (re-run 45-install-local-agent.sh)", file=sys.stderr)
    sys.exit(1)
PY
    then
        ok "agent TLS verification matches local server certificate (no tlsInsecure)"
    else
        bad "agent TLS configuration failed verification"
        fails=$((fails+1))
    fi
    if python3 - "$AGENT_CONFIG" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
sys.exit(0 if cfg.get("apiKey") and not cfg.get("enrollToken") else 1)
PY
    then
        ok "agent is enrolled with its own apiKey (no leftover enrollToken)"
    else
        bad "agent has not finished enrolling (apiKey missing or enrollToken still present in $AGENT_CONFIG)"
        fails=$((fails+1))
    fi
    check "agent matches pinned commit $EXSIEM_REF" "[[ -f $AGENT_DIR/.soda-exsiem-ref && \$(cat $AGENT_DIR/.soda-exsiem-ref) == $EXSIEM_REF ]]"
    check "agent runtime files match pinned clone" "cmp -s $EXSIEM_SRC/agent/exsiem-boot.js $AGENT_DIR/exsiem-boot.js && cmp -s $EXSIEM_SRC/agent/exsiem-agent.js $AGENT_DIR/exsiem-agent.js"
    if journalctl -u "$AGENT_SERVICE" --since "10 minutes ago" --no-pager -o cat 2>/dev/null \
        | grep -Eqi 'certificate fingerprint mismatch|ECONNREFUSED|UNABLE_TO_VERIFY|SELF_SIGNED_CERT|HTTP 401|HTTP 403'; then
        bad "recent TLS or authentication errors in journalctl -u $AGENT_SERVICE"
        fails=$((fails+1))
    else
        ok "no recent TLS or auth errors in $AGENT_SERVICE logs"
    fi
else
    warn "Local agent not installed yet. After first console login: sudo bash scripts/45-install-local-agent.sh"
fi
if [[ -x "$EXSIEM_DIR/tools/validate-install.sh" || -f "$EXSIEM_DIR/tools/validate-install.sh" ]]; then
    say "ExSIEM's own check (read-only):"; bash "$EXSIEM_DIR/tools/validate-install.sh" || { warn "validate-install.sh reported problems"; fails=$((fails+1)); }
fi
echo; [[ $fails -eq 0 ]] && ok "All checks passed. Optional: sudo bash scripts/50-send-test-logs.sh" || die "$fails check(s) failed"

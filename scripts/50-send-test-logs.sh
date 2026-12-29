#!/usr/bin/env bash
# 50: send test events so you can verify log ingestion and detections. Fake data only.
#   Default: 30 fake failed SSH logins + 1 success over UDP 5514 (RFC 5737 address 203.0.113.44, MITRE T1110).
#   --agent: write a tagged warning + sshd auth test event into local journald so the local ExSIEM agent ships it.
source "$(dirname "$0")/common.sh"
if [[ "${1:-}" == "--agent" ]]; then
    command -v logger >/dev/null || die "logger missing (util-linux)"
    systemctl is-active --quiet "$AGENT_SERVICE" || die "$AGENT_SERVICE is not running. Run scripts/45-install-local-agent.sh first."
    marker="soda-exsiem-agent-test-$(date +%s)"
    say "Writing local test events to journald (marker: $marker)"
    logger -p auth.warning -t sshd "Failed password for invalid user soda-test from 203.0.113.44 port 52999 ssh2 [$marker]"
    logger -p daemon.warning -t soda-exsiem-test "Local ExSIEM agent log pipeline test [$marker]"
    ok "Logged to local journald. Wait ~60s, then search Log Search for '$marker'."
    exit 0
fi
target="${1:-127.0.0.1}"; attacker="203.0.113.44"
command -v nc >/dev/null || die "netcat missing: sudo apt-get install -y netcat-openbsd"
say "Sending 31 fake sshd lines to $target:5514/udp"
for i in $(seq 1 30); do
    printf '<134>%s web-lab sshd[4122]: Failed password for invalid user admin from %s port %d ssh2\n' "$(date '+%b %d %H:%M:%S')" "$attacker" $((52100 + i)) | nc -u -w1 "$target" 5514
done
printf '<86>%s web-lab sshd[4122]: Accepted password for admin from %s port 52199 ssh2\n' "$(date '+%b %d %H:%M:%S')" "$attacker" | nc -u -w1 "$target" 5514
ok "Sent. In the console: Log Search for '$attacker last 1h', then Alerts and Offenses."

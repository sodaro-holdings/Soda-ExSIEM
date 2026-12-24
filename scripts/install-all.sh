#!/usr/bin/env bash
# install-all.sh: Guided end-to-end Soda-ExSIEM deployment (steps 00 -> 10 -> 20 -> 30 -> 40 -> optional 60).
# Usage: sudo bash scripts/install-all.sh [--reviewed] [--skip-backup]
source "$(dirname "$0")/common.sh"
need_root; load_conf

reviewed_flag=()
skip_backup="no"
for arg in "$@"; do
    case "$arg" in
        --reviewed) reviewed_flag=(--reviewed) ;;
        --skip-backup) skip_backup="yes" ;;
        -h|--help)
            echo "Usage: sudo bash $0 [--reviewed] [--skip-backup]"
            exit 0
            ;;
        *) die "Unknown argument: $arg" ;;
    esac
done

say "Step 00/60: Preflight checks"
bash "$HERE/00-preflight.sh"

say "Step 10/60: Host hardening & UFW baseline"
bash "$HERE/10-harden-host.sh"

say "Step 20/60: Pinned ExSIEM installation"
bash "$HERE/20-install-exsiem.sh" "${reviewed_flag[@]}"

say "Step 30/60: Lockdown firewall to ADMIN_CIDRS & SYSLOG_CIDRS"
bash "$HERE/30-lockdown-firewall.sh"

say "Step 40/60: Verify deployment"
bash "$HERE/40-verify.sh"

if [[ "$skip_backup" == "no" ]]; then
    say "Step 60/60: Back up ExSIEM encryption keys & TLS material"
    bash "$HERE/60-backup-secrets.sh"
else
    warn "Skipped 60-backup-secrets.sh (--skip-backup). Run it soon and copy the archive off-host!"
fi

echo
ok "Soda-ExSIEM end-to-end installation complete."
echo "Next steps:"
echo "  1. Fetch bootstrap token: sudo journalctl -u exsiem | grep -A3 'FIRST-ADMIN BOOTSTRAP TOKEN'"
echo "  2. Open console from ADMIN_CIDRS: https://<server>/register"
echo "  3. Optional test logs: sudo bash scripts/50-send-test-logs.sh"

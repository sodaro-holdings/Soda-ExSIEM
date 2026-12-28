#!/usr/bin/env bash
# 20: clone ExSIEM at one pinned commit, show what will run, then run ExSIEM's own installer from that clone.
# Usage: sudo bash scripts/20-install-exsiem.sh [--reviewed]   (--reviewed skips the "have you read it" question)
source "$(dirname "$0")/common.sh"
need_root; load_conf
reviewed=no; [[ "${1:-}" == "--reviewed" ]] && reviewed=yes
ufw status | grep -q "Status: active" || die "ufw is not active. Run scripts/10-harden-host.sh first."
say "Source: $EXSIEM_REPO at $EXSIEM_REF"
if [[ ! -d "$EXSIEM_SRC/.git" ]]; then
    install -d -m 0755 "$(dirname "$EXSIEM_SRC")"
    git clone --filter=blob:none --quiet "$EXSIEM_REPO" "$EXSIEM_SRC"
fi
git -C "$EXSIEM_SRC" fetch --quiet origin
git -C "$EXSIEM_SRC" -c advice.detachedHead=false checkout --quiet --detach "$EXSIEM_REF"
head=$(git -C "$EXSIEM_SRC" rev-parse HEAD)
[[ "$head" == "$EXSIEM_REF" ]] || die "Checked out $head, expected $EXSIEM_REF"
[[ -z "$(git -C "$EXSIEM_SRC" status --porcelain)" ]] || die "The clone at $EXSIEM_SRC has local changes. Inspect them before installing."
ok "Pinned: $head (ExSIEM $(cat "$EXSIEM_SRC/VERSION" 2>/dev/null || echo '?'))"
echo "  install.sh sha256: $(sha256sum "$EXSIEM_SRC/install.sh" | cut -d' ' -f1)"

if [[ "${BACKUP_PG_BEFORE_INSTALL:-yes}" == "yes" ]] && systemctl is-active --quiet postgresql 2>/dev/null; then
    pg_bak_dir="/var/backups/soda-exsiem"
    install -d -m 0700 "$pg_bak_dir"
    pg_bak="$pg_bak_dir/pg-pre-install-$(date +%Y%m%d-%H%M%S).sql.gz"
    say "Backing up existing PostgreSQL cluster before install -> $pg_bak"
    if su - postgres -c "pg_dumpall" | gzip > "$pg_bak"; then
        chmod 600 "$pg_bak"
        ok "PostgreSQL backup saved: $pg_bak ($(du -h "$pg_bak" | cut -f1))"
    else
        warn "PostgreSQL pre-install dump failed; check PostgreSQL health before continuing"
    fi
fi

args=(--mode standalone)
case "$TLS_MODE" in
    self-signed) args+=(--tls-self-signed) ;;
    own) [[ -f "$TLS_CERT" && -f "$TLS_KEY" ]] || die "TLS_MODE=own needs TLS_CERT and TLS_KEY files"; args+=(--tls-cert "$TLS_CERT" --tls-key "$TLS_KEY") ;;
    *) die "TLS_MODE must be self-signed or own (this project never installs plain HTTP)" ;;
esac
[[ -n "${TLS_SERVER_NAME:-}" ]] && args+=(--tls-server-name "$TLS_SERVER_NAME")
[[ "${NO_PHONE_HOME:-yes}" == "yes" ]] && args+=(--no-phone-home)
[[ "${ENABLE_BEATS:-no}" == "yes" ]] && args+=(--enable-beats)
[[ -n "${AI_ENDPOINTS:-}" ]] && args+=(--ai-endpoints "$AI_ENDPOINTS")
[[ "${ASSUME_YES:-no}" == "yes" ]] && args+=(--yes)

say "Will run, as root, from the pinned clone:"
echo "  cd $EXSIEM_SRC && bash install.sh ${args[*]}"
if [[ "$reviewed" != yes ]]; then
    echo
    echo "Read it first:  less $EXSIEM_SRC/install.sh   (and README.md, GETTING_STARTED.md)"
    read -rp "Type 'installed-code-reviewed' to continue: " answer
    [[ "$answer" == "installed-code-reviewed" ]] || die "Stopped. Nothing was installed."
fi
cd "$EXSIEM_SRC"
bash install.sh "${args[@]}"
if [[ "$TLS_MODE" == "self-signed" && -f /etc/exsiem/tls/server.crt ]]; then
    say "Publishing self-signed server certificate for endpoint agents (AGENT_SERVER_CA_FILE)"
    install -d -m 0755 /var/lib/exsiem
    install -m 0644 /etc/exsiem/tls/server.crt /var/lib/exsiem/agent-server-ca.crt
    set_env_kv AGENT_SERVER_CA_FILE /var/lib/exsiem/agent-server-ca.crt
    systemctl restart exsiem
    ok "Endpoint installers will now automatically carry /var/lib/exsiem/agent-server-ca.crt"
fi
echo
ok "ExSIEM installed. Next: sudo bash scripts/30-lockdown-firewall.sh"
echo "Open the console at https://<this-server>/register from an ADMIN_CIDRS address. The one-time bootstrap token is in: journalctl -u exsiem"

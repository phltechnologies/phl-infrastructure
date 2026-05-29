#!/usr/bin/env bash
# =============================================================================
# PHL Technologies — Rolling Update Script
# Pulls latest from GitHub, rebuilds, restarts services with zero-downtime swap.
# Run as root whenever a new phl/v* release is published.
# Usage: bash 05-update.sh [service]
#   service: dcrdata | vspd | politeia | politeiagui | all (default: all)
# =============================================================================
set -euo pipefail

TARGET="${1:-all}"
LOG_DIR="/var/log/phl"
export PATH=$PATH:/usr/local/go/bin

log()  { echo -e "\n\033[1;36m[phl-update]\033[0m $*"; }
ok()   { echo -e "\033[1;32m  ✓\033[0m $*"; }
fail() { echo -e "\033[1;31m  ✗\033[0m $*"; }

update_dcrdata() {
    log "Updating phl-dcrdata..."
    git -C /opt/phl/src/phl-dcrdata pull --rebase || git -C /opt/phl/src/phl-dcrdata fetch --all
    cd /opt/phl/src/phl-dcrdata
    go build -v -ldflags="-s -w" -o /opt/phl/bin/dcrdata.new ./cmd/dcrdata
    mv /opt/phl/bin/dcrdata.new /opt/phl/bin/dcrdata
    systemctl restart phl-dcrdata
    sleep 3
    systemctl is-active phl-dcrdata && ok "dcrdata restarted" || fail "dcrdata restart failed"
}

update_vspd() {
    log "Updating phl-vspd..."
    git -C /opt/phl/src/phl-vspd pull --rebase
    cd /opt/phl/src/phl-vspd
    go build -v -ldflags="-s -w" -o /opt/phl/bin/vspd.new .
    mv /opt/phl/bin/vspd.new /opt/phl/bin/vspd
    systemctl restart phl-vspd
    sleep 3
    systemctl is-active phl-vspd && ok "vspd restarted" || fail "vspd restart failed"
}

update_dcrwallet() {
    log "Updating phl-dcrwallet..."
    git -C /opt/phl/src/phl-dcrwallet pull --rebase
    cd /opt/phl/src/phl-dcrwallet
    go build -v -ldflags="-s -w" -o /opt/phl/bin/dcrwallet.new .
    mv /opt/phl/bin/dcrwallet.new /opt/phl/bin/dcrwallet
    systemctl restart phl-dcrwallet
    sleep 3
    systemctl is-active phl-dcrwallet && ok "dcrwallet restarted" || fail "dcrwallet restart failed"
}

update_politeia() {
    log "Updating phl-politeia..."
    git -C /opt/phl/src/phl-politeia pull --rebase
    cd /opt/phl/src/phl-politeia
    go build -v -ldflags="-s -w" -o /opt/phl/bin/politeiad.new   ./politeiad
    go build -v -ldflags="-s -w" -o /opt/phl/bin/politeiawww.new ./politeiawww
    mv /opt/phl/bin/politeiad.new   /opt/phl/bin/politeiad
    mv /opt/phl/bin/politeiawww.new /opt/phl/bin/politeiawww
    systemctl restart phl-politeiad phl-politeiawww
    sleep 3
    systemctl is-active phl-politeiad  && ok "politeiad restarted"  || fail "politeiad restart failed"
    systemctl is-active phl-politeiawww && ok "politeiawww restarted" || fail "politeiawww restart failed"
}

update_politeiagui() {
    log "Updating phl-politeiagui..."
    git -C /opt/phl/src/phl-politeiagui pull --rebase
    cd /opt/phl/src/phl-politeiagui
    npm ci --prefer-offline --quiet
    REACT_APP_API_URL="${API_URL:-https://governance.phltechnologies.com}" \
    NODE_ENV=production npm run build 2>&1 | tail -5
    BUILD_DIR="build"; [[ -d "dist" ]] && BUILD_DIR="dist"
    rsync -a --delete "$BUILD_DIR/" /opt/phl/www/politeiagui/
    chown -R www-data:www-data /opt/phl/www/politeiagui
    systemctl reload nginx
    ok "politeiagui deployed (no restart needed — static files)"
}

status_all() {
    log "Service status:"
    for svc in phl-dcrd phl-dcrwallet phl-dcrdata phl-vspd phl-politeiad phl-politeiawww; do
        STATUS=$(systemctl is-active "$svc" 2>/dev/null || echo "not-found")
        if [[ "$STATUS" == "active" ]]; then
            ok "$svc: $STATUS"
        else
            fail "$svc: $STATUS"
        fi
    done
}

case "$TARGET" in
    dcrdata)    update_dcrdata ;;
    vspd)       update_vspd; update_dcrwallet ;;
    politeia)   update_politeia ;;
    politeiagui) update_politeiagui ;;
    all)
        update_dcrdata
        update_vspd
        update_dcrwallet
        update_politeia
        update_politeiagui
        ;;
    status)     status_all; exit 0 ;;
    *)
        echo "Usage: $0 [dcrdata|vspd|politeia|politeiagui|all|status]"
        exit 1
        ;;
esac

log "Update complete — $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
status_all

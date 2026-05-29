#!/usr/bin/env bash
# =============================================================================
# PHL Technologies — Deploy phl-vspd (Voting Service Provider)
# Also installs dcrd (full node) and dcrwallet (voting wallet).
# A full Decred node sync is required (~20GB, 4-8 hours first time).
# =============================================================================
set -euo pipefail

DOMAIN="${DOMAIN:-vsp.phltechnologies.com}"
PHL_USER="phl"
VSPD_REPO="https://github.com/phltechnologies/phl-vspd.git"
DCRD_REPO="https://github.com/decred/dcrd.git"          # use upstream dcrd
WALLET_REPO="https://github.com/phltechnologies/phl-dcrwallet.git"
INSTALL_DIR="/opt/phl"
DATA_DIR="/opt/phl/data"
LOG_DIR="/var/log/phl"
VSPD_PORT="9113"   # internal vspd port

log()  { echo -e "\n\033[1;36m[phl-vspd]\033[0m $*"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*"; }

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }
export PATH=$PATH:/usr/local/go/bin

# ── Build dcrd ────────────────────────────────────────────────────────────────
log "Building dcrd (full node)..."
DCRD_SRC="/opt/phl/src/dcrd"
if [[ -d "$DCRD_SRC/.git" ]]; then
    git -C "$DCRD_SRC" pull --rebase
else
    git clone --depth=1 "$DCRD_REPO" "$DCRD_SRC"
fi
cd "$DCRD_SRC"
go build -v -ldflags="-s -w" -o "$INSTALL_DIR/bin/dcrd" ./cmd/dcrd
go build -v -ldflags="-s -w" -o "$INSTALL_DIR/bin/dcrctl" ./cmd/dcrctl
log "dcrd built: $($INSTALL_DIR/bin/dcrd --version)"

# ── Build dcrwallet ───────────────────────────────────────────────────────────
log "Building phl-dcrwallet..."
WALLET_SRC="/opt/phl/src/phl-dcrwallet"
if [[ -d "$WALLET_SRC/.git" ]]; then
    git -C "$WALLET_SRC" pull --rebase
else
    git clone --depth=1 "$WALLET_REPO" "$WALLET_SRC"
fi
cd "$WALLET_SRC"
go build -v -ldflags="-s -w" -o "$INSTALL_DIR/bin/dcrwallet" .
log "dcrwallet built"

# ── Build vspd ────────────────────────────────────────────────────────────────
log "Building phl-vspd..."
VSPD_SRC="/opt/phl/src/phl-vspd"
if [[ -d "$VSPD_SRC/.git" ]]; then
    git -C "$VSPD_SRC" pull --rebase
else
    git clone --depth=1 "$VSPD_REPO" "$VSPD_SRC"
fi
cd "$VSPD_SRC"
go build -v -ldflags="-s -w" -o "$INSTALL_DIR/bin/vspd" .
log "vspd built"

# ── Data directories ──────────────────────────────────────────────────────────
mkdir -p "$DATA_DIR"/{dcrd,dcrwallet,vspd}
chown -R $PHL_USER:$PHL_USER "$DATA_DIR"

# ── dcrd config ───────────────────────────────────────────────────────────────
log "Writing dcrd config..."
DCRD_RPCPASS=$(openssl rand -hex 16)
cat > "$DATA_DIR/dcrd/dcrd.conf" << EOF
[Application Options]
; Network
; testnet=1   ; uncomment for testnet

; RPC
rpcuser     = dcrdrpc
rpcpass     = $DCRD_RPCPASS
rpccert     = $DATA_DIR/dcrd/rpc.cert
rpckey      = $DATA_DIR/dcrd/rpc.key

; Allow connections from dcrwallet and vspd on localhost
rpclisten   = 127.0.0.1:9109

; Data
datadir     = $DATA_DIR/dcrd
logdir      = $LOG_DIR

; Performance
maxpeers    = 125
EOF

# Store rpcpass for other services to read
echo "$DCRD_RPCPASS" > /opt/phl/config/dcrd-rpcpass
chmod 600 /opt/phl/config/dcrd-rpcpass
chown $PHL_USER:$PHL_USER /opt/phl/config/dcrd-rpcpass

# ── dcrwallet config ──────────────────────────────────────────────────────────
log "Writing dcrwallet config..."
WALLET_PASS=$(openssl rand -hex 24)
cat > "$DATA_DIR/dcrwallet/dcrwallet.conf" << EOF
[Application Options]
; dcrd connection
dcrduser    = dcrdrpc
dcrdpass    = $DCRD_RPCPASS
cafile      = $DATA_DIR/dcrd/rpc.cert

; RPC — for vspd to connect
username    = dcrwallet
password    = $WALLET_PASS
rpclisten   = 127.0.0.1:9110

; VSP mode — voting only wallet
vsp         = 1

; Data
appdata     = $DATA_DIR/dcrwallet
logdir      = $LOG_DIR
EOF
echo "$WALLET_PASS" > /opt/phl/config/wallet-rpcpass
chmod 600 /opt/phl/config/wallet-rpcpass
chown $PHL_USER:$PHL_USER /opt/phl/config/wallet-rpcpass

# ── vspd config ───────────────────────────────────────────────────────────────
log "Writing vspd config..."
VSPD_SECRET=$(openssl rand -hex 32)
cat > "$DATA_DIR/vspd/vspd.conf" << EOF
[Application Options]
; Network
; testnet=1

; Listen
listen          = 127.0.0.1:$VSPD_PORT

; dcrd
dcrdhost        = 127.0.0.1:9109
dcrduser        = dcrdrpc
dcrdpass        = $DCRD_RPCPASS
dcrdcert        = $DATA_DIR/dcrd/rpc.cert

; dcrwallet
wallethost      = 127.0.0.1:9110
walletuser      = dcrwallet
walletpassword  = $WALLET_PASS

; VSP identity
vspclosed       = 0
maxvotesperticket = 1

; Cookie secret — keep this safe
cookiesecret    = $VSPD_SECRET

; Fee
feexpub         = CHANGEME_FEE_XPUB   ; generate with: dcrwallet --getmasterpubkey

; Admin
adminpass       = CHANGEME_ADMIN_PASS

; Data
datadir         = $DATA_DIR/vspd
logdir          = $LOG_DIR
EOF
chown -R $PHL_USER:$PHL_USER "$DATA_DIR/vspd"

# ── Systemd services ──────────────────────────────────────────────────────────
log "Installing systemd services..."

# dcrd
cat > /etc/systemd/system/phl-dcrd.service << EOF
[Unit]
Description=PHL Technologies — Decred Full Node (dcrd)
Documentation=https://github.com/decred/dcrd
After=network.target

[Service]
Type=simple
User=$PHL_USER
Group=$PHL_USER
ExecStart=/opt/phl/bin/dcrd --configfile=$DATA_DIR/dcrd/dcrd.conf
Restart=on-failure
RestartSec=30
StandardOutput=append:$LOG_DIR/dcrd.log
StandardError=append:$LOG_DIR/dcrd-error.log
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

# dcrwallet
cat > /etc/systemd/system/phl-dcrwallet.service << EOF
[Unit]
Description=PHL Technologies — Decred Voting Wallet (dcrwallet)
After=network.target phl-dcrd.service
Requires=phl-dcrd.service

[Service]
Type=simple
User=$PHL_USER
Group=$PHL_USER
ExecStart=/opt/phl/bin/dcrwallet --configfile=$DATA_DIR/dcrwallet/dcrwallet.conf
Restart=on-failure
RestartSec=30
StandardOutput=append:$LOG_DIR/dcrwallet.log
StandardError=append:$LOG_DIR/dcrwallet-error.log
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

# vspd
cat > /etc/systemd/system/phl-vspd.service << EOF
[Unit]
Description=PHL Technologies — Voting Service Provider (vspd)
Documentation=https://github.com/phltechnologies/phl-vspd
After=network.target phl-dcrd.service phl-dcrwallet.service
Requires=phl-dcrd.service phl-dcrwallet.service

[Service]
Type=simple
User=$PHL_USER
Group=$PHL_USER
WorkingDirectory=$DATA_DIR/vspd
ExecStart=/opt/phl/bin/vspd --configfile=$DATA_DIR/vspd/vspd.conf
Restart=on-failure
RestartSec=30
StandardOutput=append:$LOG_DIR/vspd.log
StandardError=append:$LOG_DIR/vspd-error.log
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable phl-dcrd phl-dcrwallet phl-vspd

# ── Nginx config ──────────────────────────────────────────────────────────────
log "Writing nginx config for $DOMAIN..."
cat > /etc/nginx/sites-available/phl-vspd << EOF
server {
    listen 80;
    server_name $DOMAIN;
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name $DOMAIN;

    ssl_certificate     /etc/letsencrypt/live/$DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$DOMAIN/privkey.pem;
    include             /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam         /etc/letsencrypt/ssl-dhparams.pem;

    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;

    access_log /var/log/nginx/phl-vspd-access.log;
    error_log  /var/log/nginx/phl-vspd-error.log;

    # Rate limiting — VSP API
    limit_req_zone \$binary_remote_addr zone=vspd:10m rate=10r/s;
    limit_req zone=vspd burst=20 nodelay;

    location / {
        proxy_pass         http://127.0.0.1:$VSPD_PORT;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Real-IP         \$remote_addr;
        proxy_set_header   X-Forwarded-For   \$proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto https;
        proxy_read_timeout 60s;
    }
}
EOF

ln -sf /etc/nginx/sites-available/phl-vspd /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx

# ── Start dcrd ────────────────────────────────────────────────────────────────
log "Starting dcrd (chain sync will begin — takes 4-8 hours)..."
systemctl start phl-dcrd
sleep 5
systemctl is-active phl-dcrd && log "✓ dcrd running" || warn "dcrd not active — check: journalctl -u phl-dcrd -n 50"

log "✓ VSP deployment complete!"
echo ""
echo "  VSP URL:         https://$DOMAIN"
echo ""
echo "  ⚠ MANUAL STEPS REQUIRED before VSP goes live:"
echo "  1. Wait for dcrd to fully sync:     journalctl -u phl-dcrd -f"
echo "  2. Create voting wallet:            sudo -u phl /opt/phl/bin/dcrwallet --create"
echo "  3. Get fee xpub:                    sudo -u phl /opt/phl/bin/dcrwallet --getmasterpubkey"
echo "  4. Update feexpub in:               $DATA_DIR/vspd/vspd.conf"
echo "  5. Set admin password in:           $DATA_DIR/vspd/vspd.conf"
echo "  6. Start wallet + vspd:             systemctl start phl-dcrwallet phl-vspd"
echo "  7. Register at:                     https://vsp.decred.org/submit"
echo ""
echo "  Saved secrets:"
echo "    dcrd rpcpass:   /opt/phl/config/dcrd-rpcpass"
echo "    wallet rpcpass: /opt/phl/config/wallet-rpcpass"

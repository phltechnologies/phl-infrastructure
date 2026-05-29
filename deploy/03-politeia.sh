#!/usr/bin/env bash
# =============================================================================
# PHL Technologies — Deploy phl-politeia (Governance Backend)
# =============================================================================
set -euo pipefail

DOMAIN="${DOMAIN:-governance.phltechnologies.com}"
PHL_USER="phl"
REPO="https://github.com/phltechnologies/phl-politeia.git"
INSTALL_DIR="/opt/phl/src/phl-politeia"
DATA_DIR="/opt/phl/data/politeia"
LOG_DIR="/var/log/phl"
PORT_POLITEIAD="4443"
PORT_POLITEIAWWW="4444"
DB_NAME="politeia"
DB_USER="phl"
DB_PASS="phlsecure2026"

log() { echo -e "\n\033[1;36m[phl-politeia]\033[0m $*"; }

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }
export PATH=$PATH:/usr/local/go/bin

# ── Build ─────────────────────────────────────────────────────────────────────
log "Cloning / updating phl-politeia..."
if [[ -d "$INSTALL_DIR/.git" ]]; then
    git -C "$INSTALL_DIR" pull --rebase
else
    git clone --depth=1 "$REPO" "$INSTALL_DIR"
fi

log "Building politeiad and politeiawww..."
cd "$INSTALL_DIR"
go build -v -ldflags="-s -w" -o /opt/phl/bin/politeiad   ./politeiad
go build -v -ldflags="-s -w" -o /opt/phl/bin/politeiawww ./politeiawww
go build -v -ldflags="-s -w" -o /opt/phl/bin/politeiavoter ./politeiavoter 2>/dev/null || true

# ── Config ────────────────────────────────────────────────────────────────────
log "Writing politeia configs..."
mkdir -p "$DATA_DIR"/{politeiad,politeiawww}

cat > "$DATA_DIR/politeiad/politeiad.conf" << EOF
[Application Options]
rpchost     = 127.0.0.1
rpcport     = $PORT_POLITEIAD
rpccert     = $DATA_DIR/politeiad/https.cert
rpckey      = $DATA_DIR/politeiad/https.key
datadir     = $DATA_DIR/politeiad
logdir      = $LOG_DIR
EOF

ADMIN_PASS=$(openssl rand -hex 20)
cat > "$DATA_DIR/politeiawww/politeiawww.conf" << EOF
[Application Options]
rpchost         = 127.0.0.1:$PORT_POLITEIAD
rpccert         = $DATA_DIR/politeiad/https.cert

dbhost          = 127.0.0.1
dbname          = $DB_NAME
dbusername      = $DB_USER
dbpassword      = $DB_PASS

listen          = 127.0.0.1:$PORT_POLITEIAWWW
testnet         = 0

datadir         = $DATA_DIR/politeiawww
logdir          = $LOG_DIR
EOF

echo "$ADMIN_PASS" > /opt/phl/config/politeia-adminpass
chmod 600 /opt/phl/config/politeia-adminpass
chown -R $PHL_USER:$PHL_USER "$DATA_DIR"

# ── Systemd ───────────────────────────────────────────────────────────────────
cat > /etc/systemd/system/phl-politeiad.service << EOF
[Unit]
Description=PHL Technologies — politeiad (Politeia Backend Storage)
After=network.target postgresql.service

[Service]
Type=simple
User=$PHL_USER
ExecStart=/opt/phl/bin/politeiad --configfile=$DATA_DIR/politeiad/politeiad.conf
Restart=on-failure
RestartSec=15
StandardOutput=append:$LOG_DIR/politeiad.log
StandardError=append:$LOG_DIR/politeiad-error.log
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/phl-politeiawww.service << EOF
[Unit]
Description=PHL Technologies — politeiawww (Politeia API)
After=network.target postgresql.service phl-politeiad.service
Requires=phl-politeiad.service

[Service]
Type=simple
User=$PHL_USER
ExecStart=/opt/phl/bin/politeiawww --configfile=$DATA_DIR/politeiawww/politeiawww.conf
Restart=on-failure
RestartSec=15
StandardOutput=append:$LOG_DIR/politeiawww.log
StandardError=append:$LOG_DIR/politeiawww-error.log
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable phl-politeiad phl-politeiawww

# ── Nginx ─────────────────────────────────────────────────────────────────────
cat > /etc/nginx/sites-available/phl-politeia << EOF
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

    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains" always;
    add_header X-Frame-Options "DENY" always;

    access_log /var/log/nginx/phl-politeia-access.log;
    error_log  /var/log/nginx/phl-politeia-error.log;

    limit_req_zone \$binary_remote_addr zone=politeia:10m rate=5r/s;
    limit_req zone=politeia burst=15 nodelay;

    location /api/ {
        proxy_pass         http://127.0.0.1:$PORT_POLITEIAWWW/api/;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Real-IP         \$remote_addr;
        proxy_set_header   X-Forwarded-For   \$proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto https;
        client_max_body_size 10m;
    }

    # Serve politeiagui static files if deployed on same host
    location / {
        root /opt/phl/www/politeiagui;
        try_files \$uri \$uri/ /index.html;
        expires 1h;
    }
}
EOF

ln -sf /etc/nginx/sites-available/phl-politeia /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx

systemctl start phl-politeiad
sleep 3
systemctl start phl-politeiawww

log "✓ Politeia deployment complete!"
echo ""
echo "  API URL: https://$DOMAIN/api/"
echo "  Admin password saved: /opt/phl/config/politeia-adminpass"

#!/usr/bin/env bash
# =============================================================================
# PHL Technologies — Deploy phl-dcrdata (Block Explorer)
# Builds from source, installs systemd service, wires up nginx.
# Requires: 00-setup.sh already run, PostgreSQL running, dcrd synced.
# =============================================================================
set -euo pipefail

DOMAIN="${DOMAIN:-explorer.phltechnologies.com}"
PHL_USER="phl"
REPO="https://github.com/phltechnologies/phl-dcrdata.git"
INSTALL_DIR="/opt/phl/dcrdata"
DATA_DIR="/opt/phl/data/dcrdata"
LOG_DIR="/var/log/phl"
DB_NAME="dcrdata"
DB_USER="phl"
DB_PASS="phlsecure2026"
LISTEN_PORT="7778"

log() { echo -e "\n\033[1;36m[phl-dcrdata]\033[0m $*"; }

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }

# ── Build ─────────────────────────────────────────────────────────────────────
log "Cloning / updating phl-dcrdata..."
if [[ -d "$INSTALL_DIR/.git" ]]; then
    git -C "$INSTALL_DIR" pull --rebase
else
    git clone --depth=1 "$REPO" "$INSTALL_DIR"
fi

log "Building dcrdata..."
export PATH=$PATH:/usr/local/go/bin
cd "$INSTALL_DIR"
go build -v -ldflags="-s -w" -o /opt/phl/bin/dcrdata ./cmd/dcrdata

log "Building pgsync (if present)..."
[[ -d "./cmd/pgsync" ]] && go build -o /opt/phl/bin/pgsync ./cmd/pgsync || true

# ── Config ────────────────────────────────────────────────────────────────────
log "Writing dcrdata config..."
mkdir -p "$DATA_DIR"
cat > "$DATA_DIR/dcrdata.conf" << EOF
; PHL dcrdata configuration
[Application Options]

; PostgreSQL
dbname      = $DB_NAME
dbuser      = $DB_USER
dbpass      = $DB_PASS

; Listen
listen      = 127.0.0.1:$LISTEN_PORT

; dcrd connection (update if dcrd runs on a different host)
dcrduser    = dcrdrpc
dcrdpass    = CHANGE_ME_DCRDRPC_PASS
dcrdcert    = /home/$PHL_USER/.dcrd/rpc.cert

; Cache and data
datadir     = $DATA_DIR
logdir      = $LOG_DIR
loglevel    = info

; API
apilistenaddr = 127.0.0.1:7779
EOF
chown -R $PHL_USER:$PHL_USER "$DATA_DIR"

# ── Systemd service ───────────────────────────────────────────────────────────
log "Installing systemd service..."
cat > /etc/systemd/system/phl-dcrdata.service << EOF
[Unit]
Description=PHL Technologies — dcrdata Block Explorer
Documentation=https://github.com/phltechnologies/phl-dcrdata
After=network.target postgresql.service
Requires=postgresql.service

[Service]
Type=simple
User=$PHL_USER
Group=$PHL_USER
WorkingDirectory=$DATA_DIR
ExecStart=/opt/phl/bin/dcrdata --configfile=$DATA_DIR/dcrdata.conf
Restart=on-failure
RestartSec=10
StandardOutput=append:$LOG_DIR/dcrdata.log
StandardError=append:$LOG_DIR/dcrdata-error.log

; Security hardening
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ReadWritePaths=$DATA_DIR $LOG_DIR

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable phl-dcrdata

# ── Nginx config ──────────────────────────────────────────────────────────────
log "Writing nginx config for $DOMAIN..."
cat > /etc/nginx/sites-available/phl-dcrdata << EOF
server {
    listen 80;
    server_name $DOMAIN;
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name $DOMAIN;

    # SSL — managed by certbot
    ssl_certificate     /etc/letsencrypt/live/$DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$DOMAIN/privkey.pem;
    include             /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam         /etc/letsencrypt/ssl-dhparams.pem;

    # Security
    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;
    add_header Content-Security-Policy "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:;" always;

    # Logging
    access_log /var/log/nginx/phl-dcrdata-access.log;
    error_log  /var/log/nginx/phl-dcrdata-error.log;

    # Rate limiting
    limit_req_zone \$binary_remote_addr zone=dcrdata:10m rate=30r/s;
    limit_req zone=dcrdata burst=60 nodelay;

    # Proxy to dcrdata
    location / {
        proxy_pass         http://127.0.0.1:$LISTEN_PORT;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Real-IP         \$remote_addr;
        proxy_set_header   X-Forwarded-For   \$proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto \$scheme;
        proxy_read_timeout 120s;
        proxy_buffering    on;
        proxy_buffer_size  16k;
        proxy_buffers      8 16k;
    }

    # WebSocket for live data
    location /ws {
        proxy_pass          http://127.0.0.1:$LISTEN_PORT/ws;
        proxy_http_version  1.1;
        proxy_set_header    Upgrade    \$http_upgrade;
        proxy_set_header    Connection "upgrade";
        proxy_set_header    Host       \$host;
        proxy_read_timeout  3600s;
    }

    # API — higher rate limit for API consumers
    location /api/ {
        limit_req zone=dcrdata burst=120 nodelay;
        proxy_pass http://127.0.0.1:7779/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }

    # Static asset caching
    location ~* \.(js|css|png|jpg|svg|ico|woff2?)$ {
        proxy_pass http://127.0.0.1:$LISTEN_PORT;
        expires 7d;
        add_header Cache-Control "public, immutable";
    }
}
EOF

ln -sf /etc/nginx/sites-available/phl-dcrdata /etc/nginx/sites-enabled/
nginx -t
systemctl reload nginx

# ── Start ─────────────────────────────────────────────────────────────────────
log "Starting phl-dcrdata..."
systemctl start phl-dcrdata || log "⚠ Service failed to start — check: journalctl -u phl-dcrdata -n 50"
sleep 3
systemctl is-active phl-dcrdata && log "✓ phl-dcrdata running" || log "⚠ Not yet running — check dcrd connection in config"

log "✓ Deployment complete!"
echo ""
echo "  Explorer URL: https://$DOMAIN"
echo "  Logs:         journalctl -u phl-dcrdata -f"
echo "  Config:       $DATA_DIR/dcrdata.conf"
echo ""
echo "  ⚠ Edit dcrdpass in config before starting:"
echo "    $DATA_DIR/dcrdata.conf"

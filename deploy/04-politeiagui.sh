#!/usr/bin/env bash
# =============================================================================
# PHL Technologies — Deploy phl-politeiagui (Governance Frontend)
# Builds React app, serves via nginx as static files.
# Can run standalone or alongside phl-politeia on the same host.
# =============================================================================
set -euo pipefail

DOMAIN="${DOMAIN:-governance.phltechnologies.com}"
API_URL="${API_URL:-https://governance.phltechnologies.com}"
REPO="https://github.com/phltechnologies/phl-politeiagui.git"
SRC_DIR="/opt/phl/src/phl-politeiagui"
SERVE_DIR="/opt/phl/www/politeiagui"
LOG_DIR="/var/log/phl"

log() { echo -e "\n\033[1;36m[phl-politeiagui]\033[0m $*"; }

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }

# ── Node.js ───────────────────────────────────────────────────────────────────
if ! command -v node &>/dev/null; then
    log "Installing Node.js 20..."
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
    apt-get install -y nodejs
fi
log "Node: $(node --version) | npm: $(npm --version)"

# ── Clone / update ────────────────────────────────────────────────────────────
log "Cloning / updating phl-politeiagui..."
if [[ -d "$SRC_DIR/.git" ]]; then
    git -C "$SRC_DIR" pull --rebase
else
    git clone --depth=1 "$REPO" "$SRC_DIR"
fi

# ── Build ─────────────────────────────────────────────────────────────────────
log "Installing npm dependencies..."
cd "$SRC_DIR"
npm ci --prefer-offline --quiet

log "Building production bundle..."
REACT_APP_API_URL="$API_URL" \
NODE_ENV=production \
npm run build 2>&1 | tail -20

BUILD_DIR="$SRC_DIR/build"
[[ -d "$BUILD_DIR" ]] || BUILD_DIR="$SRC_DIR/dist"
[[ -d "$BUILD_DIR" ]] || { echo "ERROR: Build output not found"; exit 1; }

# ── Deploy to serve dir ───────────────────────────────────────────────────────
log "Deploying to $SERVE_DIR..."
mkdir -p "$SERVE_DIR"
rsync -a --delete "$BUILD_DIR/" "$SERVE_DIR/"
chown -R www-data:www-data "$SERVE_DIR"

# ── Nginx config ──────────────────────────────────────────────────────────────
log "Writing nginx config for $DOMAIN..."
cat > /etc/nginx/sites-available/phl-politeiagui << EOF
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
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Content-Security-Policy "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https:; connect-src 'self' $API_URL;" always;

    access_log /var/log/nginx/phl-politeiagui-access.log;
    error_log  /var/log/nginx/phl-politeiagui-error.log;

    root $SERVE_DIR;
    index index.html;

    # SPA routing — send all routes to index.html
    location / {
        try_files \$uri \$uri/ /index.html;
    }

    # Static assets — long cache
    location ~* \.(js|css|png|jpg|jpeg|gif|svg|ico|woff|woff2|ttf|eot)$ {
        expires 1y;
        add_header Cache-Control "public, immutable";
        access_log off;
    }

    # HTML — no cache (always fresh)
    location ~* \.html$ {
        expires -1;
        add_header Cache-Control "no-store, no-cache, must-revalidate";
    }

    # Proxy API calls to politeiawww if on same host
    location /api/ {
        proxy_pass         http://127.0.0.1:4444/api/;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Real-IP         \$remote_addr;
        proxy_set_header   X-Forwarded-Proto https;
    }
}
EOF

# Remove old config if politeia already set this domain
rm -f /etc/nginx/sites-enabled/phl-politeia
ln -sf /etc/nginx/sites-available/phl-politeiagui /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx

log "✓ politeiagui deployed!"
echo ""
echo "  Governance UI: https://$DOMAIN"
echo "  Served from:   $SERVE_DIR"
echo ""
echo "  To redeploy after updates:"
echo "    DOMAIN=$DOMAIN API_URL=$API_URL bash 04-politeiagui.sh"

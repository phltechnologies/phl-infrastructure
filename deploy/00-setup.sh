#!/usr/bin/env bash
# =============================================================================
# PHL Technologies — VPS Base Setup
# Run once on a fresh Ubuntu 22.04 / Debian 12 server as root.
# Sets up: nginx, PostgreSQL, certbot, Go, firewall, phl system user.
# =============================================================================
set -euo pipefail

# ── Config — edit before running ─────────────────────────────────────────────
DOMAIN="${DOMAIN:-phltechnologies.com}"      # Your domain
EMAIL="${EMAIL:-admin@phltechnologies.com}"  # For Let's Encrypt
PHL_USER="phl"
GO_VERSION="1.22.3"
# ─────────────────────────────────────────────────────────────────────────────

log() { echo -e "\n\033[1;36m[PHL]\033[0m $*"; }
die() { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash 00-setup.sh"

log "Updating system packages..."
apt-get update -qq
apt-get upgrade -y -qq

log "Installing dependencies..."
apt-get install -y -qq \
    nginx \
    postgresql postgresql-contrib \
    certbot python3-certbot-nginx \
    git curl wget build-essential \
    ufw fail2ban \
    htop tmux jq \
    apt-transport-https ca-certificates

# ── Go ────────────────────────────────────────────────────────────────────────
if ! command -v go &>/dev/null || [[ "$(go version 2>/dev/null | grep -oP 'go\K[\d.]+')" != "$GO_VERSION" ]]; then
    log "Installing Go $GO_VERSION..."
    ARCH=$(dpkg --print-architecture | sed 's/amd64/amd64/;s/arm64/arm64/')
    wget -q "https://go.dev/dl/go${GO_VERSION}.linux-${ARCH}.tar.gz" -O /tmp/go.tar.gz
    rm -rf /usr/local/go
    tar -C /usr/local -xzf /tmp/go.tar.gz
    rm /tmp/go.tar.gz
    echo 'export PATH=$PATH:/usr/local/go/bin' >> /etc/profile.d/go.sh
    chmod +x /etc/profile.d/go.sh
    export PATH=$PATH:/usr/local/go/bin
    log "Go $(go version) installed"
else
    log "Go already installed: $(go version)"
fi

# ── System user ───────────────────────────────────────────────────────────────
if ! id "$PHL_USER" &>/dev/null; then
    log "Creating system user: $PHL_USER"
    useradd --system --shell /bin/bash --create-home --home-dir /home/$PHL_USER $PHL_USER
fi

# ── Directories ───────────────────────────────────────────────────────────────
log "Creating PHL directories..."
mkdir -p /opt/phl/{bin,data,logs,config}
mkdir -p /opt/phl/data/{dcrdata,vspd,politeia,decred}
mkdir -p /var/log/phl
chown -R $PHL_USER:$PHL_USER /opt/phl /var/log/phl

# ── PostgreSQL ────────────────────────────────────────────────────────────────
log "Configuring PostgreSQL..."
systemctl enable postgresql
systemctl start postgresql

# Create phl postgres user
sudo -u postgres psql -tc "SELECT 1 FROM pg_roles WHERE rolname='phl'" | grep -q 1 || \
    sudo -u postgres psql -c "CREATE USER phl WITH PASSWORD 'phlsecure2026' CREATEDB;"

# Create databases
for db in dcrdata politeia; do
    sudo -u postgres psql -tc "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1 || \
        sudo -u postgres createdb -O phl $db
    log "  Database '$db' ready"
done

# ── Nginx base config ─────────────────────────────────────────────────────────
log "Configuring nginx..."
cat > /etc/nginx/conf.d/phl-common.conf << 'EOF'
# PHL Technologies — shared nginx settings
server_tokens off;

# Security headers applied globally
add_header X-Frame-Options "SAMEORIGIN" always;
add_header X-Content-Type-Options "nosniff" always;
add_header X-XSS-Protection "1; mode=block" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;

# Gzip
gzip on;
gzip_vary on;
gzip_types text/plain text/css application/json application/javascript text/xml application/xml image/svg+xml;
EOF

# Remove default site
rm -f /etc/nginx/sites-enabled/default

# Test nginx config
nginx -t

systemctl enable nginx
systemctl restart nginx

# ── Firewall ──────────────────────────────────────────────────────────────────
log "Configuring UFW firewall..."
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow ssh
ufw allow 'Nginx Full'
# Decred network ports
ufw allow 9108/tcp comment 'dcrd mainnet p2p'
ufw allow 9109/tcp comment 'dcrd mainnet rpc'
ufw allow 4915/tcp comment 'dcrlnd'
ufw --force enable
ufw status

# ── fail2ban ──────────────────────────────────────────────────────────────────
log "Configuring fail2ban..."
cat > /etc/fail2ban/jail.local << 'EOF'
[DEFAULT]
bantime  = 3600
findtime = 600
maxretry = 5

[sshd]
enabled = true

[nginx-http-auth]
enabled = true

[nginx-limit-req]
enabled = true
EOF
systemctl enable fail2ban
systemctl restart fail2ban

# ── SSL — wildcard setup info ─────────────────────────────────────────────────
log "Setting up SSL certificate for $DOMAIN..."
certbot --nginx \
    --non-interactive \
    --agree-tos \
    --email "$EMAIL" \
    --domains "$DOMAIN,explorer.$DOMAIN,vsp.$DOMAIN,governance.$DOMAIN" \
    --redirect || \
    log "  ⚠ Certbot failed — DNS may not be pointed yet. Run manually: certbot --nginx -d $DOMAIN"

# Auto-renew
systemctl enable certbot.timer 2>/dev/null || \
    (crontab -l 2>/dev/null; echo "0 3 * * * certbot renew --quiet") | crontab -

log "✓ Base setup complete!"
echo ""
echo "Next steps:"
echo "  1. Point DNS: $DOMAIN, explorer.$DOMAIN, vsp.$DOMAIN, governance.$DOMAIN → $(curl -s ifconfig.me)"
echo "  2. Run: bash 01-dcrdata.sh        # Block explorer"
echo "  3. Run: bash 02-vspd.sh           # Voting Service Provider"
echo "  4. Run: bash 03-politeia.sh       # Governance backend"
echo "  5. Run: bash 04-politeiagui.sh    # Governance frontend"

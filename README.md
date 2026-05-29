# PHL Infrastructure

VPS deployment scripts for PHL Technologies Decred services.

## Services

| Script | Service | Description |
|--------|---------|-------------|
| `deploy/00-setup.sh` | Base | Nginx, PostgreSQL, Go, certbot, UFW |
| `deploy/01-dcrdata.sh` | Block Explorer | `explorer.phltechnologies.com` |
| `deploy/02-vspd.sh` | VSP + dcrd | `vsp.phltechnologies.com` |
| `deploy/03-politeia.sh` | Governance API | `governance.phltechnologies.com/api` |
| `deploy/04-politeiagui.sh` | Governance UI | `governance.phltechnologies.com` |
| `deploy/05-update.sh` | Rolling Update | Rebuild + restart any service |

## Quick Start

```bash
# On a fresh Ubuntu 22.04 VPS as root:
git clone https://github.com/phltechnologies/phl-infrastructure
cd phl-infrastructure

export DOMAIN=phltechnologies.com
export EMAIL=admin@phltechnologies.com

bash deploy/00-setup.sh      # Base setup (run once)
bash deploy/01-dcrdata.sh    # Block explorer
bash deploy/02-vspd.sh       # VSP + full node
bash deploy/03-politeia.sh   # Governance backend
bash deploy/04-politeiagui.sh # Governance frontend
```

## Updates

```bash
# After a new phl/v* release:
bash deploy/05-update.sh all        # Update everything
bash deploy/05-update.sh dcrdata    # Update one service
bash deploy/05-update.sh status     # Check all services
```

## Architecture

```
Internet
    │
    ▼
 Nginx (443/80)
    ├── explorer.phltechnologies.com → dcrdata :7778
    ├── vsp.phltechnologies.com      → vspd    :9113
    └── governance.phltechnologies.com
            ├── /api/  → politeiawww :4444
            └── /      → static files (politeiagui)

Internal:
    dcrd :9109 ← dcrwallet :9110 ← vspd
    dcrd :9109 ← dcrdata
    politeiad :4443 ← politeiawww
```

## Maintained by PHL Technologies
All services run PHL-maintained forks of Decred software.
Upstream: [github.com/decred](https://github.com/decred)

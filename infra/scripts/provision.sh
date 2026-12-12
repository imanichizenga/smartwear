#!/usr/bin/env bash
# One-time server setup (M10 §3) for Ubuntu 24.04 LTS. Idempotent: safe to run again.
#
#   sudo bash provision.sh                 # API + web + admin + local PostgreSQL/Redis on one box
#   sudo LOCAL_DB=0 bash provision.sh      # database on RDS / Redis on ElastiCache: skips the local servers
#
# Installs: nginx, certbot, PostgreSQL 16 + PostGIS, Redis, Python 3.12 + uv, Node 22 + pnpm, GDAL/GEOS (GeoDjango),
# libvips (images), ffmpeg (video renditions), AWS CLI (backups), unattended security upgrades, a firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
LOCAL_DB="${LOCAL_DB:-1}"
export DEBIAN_FRONTEND=noninteractive

apt-get update -q
apt-get install -yq --no-install-recommends \
  ca-certificates curl git gnupg unzip jq gettext-base \
  nginx certbot python3-certbot-nginx \
  python3.12 python3.12-venv build-essential \
  gdal-bin libgdal34t64 libgeos-c1t64 libproj25 \
  libvips42t64 ffmpeg \
  postgresql-client-16 \
  unattended-upgrades ufw fail2ban

if [ "$LOCAL_DB" = 1 ]; then
  apt-get install -yq --no-install-recommends postgresql-16 postgresql-16-postgis-3 redis-server
  # Redis: local only, with a memory ceiling; Celery + Channels + caches all live here.
  sed -i 's/^#\?\s*supervised .*/supervised systemd/' /etc/redis/redis.conf
  grep -q '^maxmemory ' /etc/redis/redis.conf || printf 'maxmemory 512mb\nmaxmemory-policy noeviction\n' >> /etc/redis/redis.conf
  systemctl enable --now postgresql redis-server
  systemctl restart redis-server
fi

# Node 22 (NodeSource) + pnpm (via corepack, pinned by package.json's packageManager)
if ! node --version 2>/dev/null | grep -q '^v22'; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -yq nodejs
fi
corepack enable
# uv (Python package manager) — system-wide binary
if ! command -v uv >/dev/null; then
  curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh
fi
# AWS CLI v2 (backups)
if ! command -v aws >/dev/null; then
  tmp=$(mktemp -d); curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip" -o "$tmp/aws.zip"
  unzip -q "$tmp/aws.zip" -d "$tmp" && "$tmp/aws/install" && rm -rf "$tmp"
fi

# App user + folders. Secrets live in /etc/smartwear (root:smartwear 0640), code in /srv/smartwear.
id smartwear >/dev/null 2>&1 || useradd --system --create-home --home-dir /srv/smartwear/shared/home --shell /bin/bash smartwear
install -d -o smartwear -g smartwear /srv/smartwear /srv/smartwear/releases /srv/smartwear/shared /srv/smartwear/shared/staticfiles
install -d -o root -g smartwear -m 0750 /etc/smartwear
install -d /var/www/certbot

# Firewall: SSH + HTTP(S) only. PostgreSQL/Redis/gunicorn/Next all listen on 127.0.0.1.
ufw allow OpenSSH >/dev/null
ufw allow 'Nginx Full' >/dev/null
ufw --force enable >/dev/null
systemctl enable --now fail2ban unattended-upgrades

# nginx: drop the default site; our site is installed by deploy.sh.
rm -f /etc/nginx/sites-enabled/default

cat <<'NEXT'

Server provisioned. Next steps (docs/DEPLOYMENT.md › First deploy):
  1. Database:  sudo -u postgres psql -c "CREATE ROLE smartwear LOGIN PASSWORD '…'" -c "CREATE DATABASE smartwear OWNER smartwear"
                sudo -u postgres psql -d smartwear -c "CREATE EXTENSION IF NOT EXISTS postgis"
  2. Secrets:   copy infra/env/*.env.example to /etc/smartwear/*.env and fill them in (chmod 0640, chgrp smartwear)
  3. Deploy key: give the smartwear user read access to the repository (ssh-keygen as smartwear, add as a deploy key)
  4. TLS:       (DNS first) sudo CERTBOT_EMAIL=you@example.com bash tls.sh
  5. Deploy:    sudo FIRST_DEPLOY=1 bash deploy.sh main
NEXT

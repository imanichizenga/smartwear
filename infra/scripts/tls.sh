#!/usr/bin/env bash
# Issue the Let's Encrypt certificates (run once, after DNS points at this server; renewals are automatic).
#   sudo CERTBOT_EMAIL=ops@example.com infra/scripts/tls.sh
# One certificate per host, named after it (the nginx template reads /etc/letsencrypt/live/<host>/).
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
# shellcheck disable=SC1091
source /etc/smartwear/deploy.env
: "${API_HOST:?}" "${WEB_HOST:?}" "${ADMIN_HOST:?}" "${CERTBOT_EMAIL:?set CERTBOT_EMAIL (expiry notices)}"
install -d /var/www/certbot
BOOT=/etc/nginx/sites-enabled/smartwear-acme.conf
if [ ! -e /etc/nginx/sites-enabled/smartwear.conf ]; then
  # No site yet: a temporary port-80 server for the ACME challenge.
  cat > "$BOOT" <<NGINX
server {
    listen 80; listen [::]:80;
    server_name $API_HOST $WEB_HOST www.$WEB_HOST $ADMIN_HOST;
    location /.well-known/acme-challenge/ { root /var/www/certbot; }
    location / { return 404; }
}
NGINX
  nginx -t && systemctl reload nginx
fi
certbot certonly --webroot -w /var/www/certbot --non-interactive --agree-tos -m "$CERTBOT_EMAIL" --keep-until-expiring --cert-name "$API_HOST" -d "$API_HOST"
certbot certonly --webroot -w /var/www/certbot --non-interactive --agree-tos -m "$CERTBOT_EMAIL" --keep-until-expiring --cert-name "$WEB_HOST" -d "$WEB_HOST" -d "www.$WEB_HOST"
certbot certonly --webroot -w /var/www/certbot --non-interactive --agree-tos -m "$CERTBOT_EMAIL" --keep-until-expiring --cert-name "$ADMIN_HOST" -d "$ADMIN_HOST"
rm -f "$BOOT"
# Reload nginx after every renewal.
install -d /etc/letsencrypt/renewal-hooks/deploy
printf '#!/bin/sh\nsystemctl reload nginx\n' > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
[ -e /etc/nginx/sites-enabled/smartwear.conf ] && nginx -t && systemctl reload nginx || true
echo "certificates ready ✓ (renewal: systemctl list-timers certbot.timer)"

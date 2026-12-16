#!/usr/bin/env bash
# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

DOMAIN="${NIFI_DOMAIN:-nifi.mountaingoat.in}"
UPSTREAM="${NIFI_UPSTREAM:-https://127.0.0.1:30443}"
EMAIL="${CERTBOT_EMAIL:-}"
WEBROOT="/var/www/certbot"
SITE_AVAILABLE="/etc/nginx/sites-available/nifi"
SITE_ENABLED="/etc/nginx/sites-enabled/nifi"
CERT_DIR="/etc/letsencrypt/live/${DOMAIN}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run this script with sudo: sudo bash $0" >&2
  exit 1
fi

if [[ ! "${DOMAIN}" =~ ^[A-Za-z0-9.-]+$ ]]; then
  echo "NIFI_DOMAIN must be a DNS hostname." >&2
  exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
  echo "This installer currently supports Ubuntu/Debian hosts using apt." >&2
  exit 1
fi

echo "Installing Nginx and Certbot..."
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y nginx certbot

install -d -m 0755 "${WEBROOT}/.well-known/acme-challenge"
install -d -m 0755 /etc/nginx/sites-available /etc/nginx/sites-enabled

# Bootstrap HTTP only so Let's Encrypt can validate the hostname using webroot.
cat > "${SITE_AVAILABLE}" <<NGINX_HTTP
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};

    location ^~ /.well-known/acme-challenge/ {
        root ${WEBROOT};
        default_type "text/plain";
        try_files \$uri =404;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}
NGINX_HTTP

ln -sfn "${SITE_AVAILABLE}" "${SITE_ENABLED}"
if [[ -L /etc/nginx/sites-enabled/default ]]; then
  rm -f /etc/nginx/sites-enabled/default
fi

nginx -t
systemctl enable --now nginx
systemctl reload nginx

echo "Requesting or reusing the Let's Encrypt certificate for ${DOMAIN}..."
CERTBOT_ARGS=(
  certonly
  --webroot
  --webroot-path "${WEBROOT}"
  --domain "${DOMAIN}"
  --non-interactive
  --agree-tos
  --keep-until-expiring
)
if [[ -n "${EMAIL}" ]]; then
  CERTBOT_ARGS+=(--email "${EMAIL}")
else
  CERTBOT_ARGS+=(--register-unsafely-without-email)
fi
certbot "${CERTBOT_ARGS[@]}"

if [[ ! -s "${CERT_DIR}/fullchain.pem" || ! -s "${CERT_DIR}/privkey.pem" ]]; then
  echo "Let's Encrypt certificate files were not created; leaving the HTTP challenge site in place." >&2
  exit 1
fi

# Nginx terminates public TLS and re-encrypts traffic to NiFi's existing
# self-signed HTTPS NodePort. Verification is disabled only for this local
# loopback upstream; browser-facing TLS uses the publicly trusted certificate.
cat > "${SITE_AVAILABLE}" <<NGINX_TLS
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};

    location ^~ /.well-known/acme-challenge/ {
        root ${WEBROOT};
        default_type "text/plain";
        try_files \$uri =404;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name ${DOMAIN};

    ssl_certificate ${CERT_DIR}/fullchain.pem;
    ssl_certificate_key ${CERT_DIR}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 1d;
    ssl_session_tickets off;

    client_max_body_size 0;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    proxy_buffering off;
    proxy_request_buffering off;

    location / {
        proxy_pass ${UPSTREAM};
        proxy_http_version 1.1;

        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Port 443;
        proxy_set_header X-ProxyScheme https;
        proxy_set_header X-ProxyHost \$host;
        proxy_set_header X-ProxyPort 443;

        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";

        proxy_ssl_server_name on;
        proxy_ssl_name ${DOMAIN};
        proxy_ssl_verify off;
    }
}
NGINX_TLS

nginx -t
systemctl reload nginx

# Certbot's package timer renews certificates. Reload Nginx after successful renewal.
install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx <<'HOOK'
#!/usr/bin/env sh
systemctl reload nginx
HOOK
chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx

systemctl enable --now certbot.timer >/dev/null 2>&1 || true

echo
echo "Nginx reverse proxy is configured."
echo "Public URL: https://${DOMAIN}/nifi/"
echo "Upstream: ${UPSTREAM}"
echo
echo "Confirm inbound TCP 80 and 443 are allowed in the EC2 security group."
echo "After validating port 443, remove public inbound access to NodePort 30443."

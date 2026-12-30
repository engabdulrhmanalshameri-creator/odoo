#!/usr/bin/env bash
set -Eeuo pipefail

if [[ ${EUID} -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E bash "$0" "$@"
  fi
  echo "Run this script as root or install sudo." >&2
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
cd "$SCRIPT_DIR"

if [[ ! -f /etc/os-release ]]; then
  echo "Cannot identify this Linux distribution." >&2
  exit 1
fi
# shellcheck disable=SC1091
source /etc/os-release
if [[ "$ID" != ubuntu || ! "$VERSION_ID" =~ ^(22\.04|24\.04)$ ]]; then
  echo "Supported hosts are Ubuntu 22.04 and 24.04; found ${PRETTY_NAME:-unknown}." >&2
  exit 1
fi

if [[ ! -f "$ENV_FILE" ]]; then
  read -r -p "ERP domain (for example erp.example.com): " DOMAIN_INPUT
  read -r -p "Let's Encrypt email: " EMAIL_INPUT
  DOMAIN_VALUE="${ODOO_DOMAIN:-$DOMAIN_INPUT}"
  EMAIL_VALUE="${CERTBOT_EMAIL:-$EMAIL_INPUT}"
  if [[ -z "$DOMAIN_VALUE" || -z "$EMAIL_VALUE" ]]; then
    echo "A domain and email address are required." >&2
    exit 1
  fi
  if [[ ! "$DOMAIN_VALUE" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo "Use a single hostname such as erp.example.com (no scheme or path)." >&2
    exit 1
  fi
  umask 077
  cat > "$ENV_FILE" <<EOF
ODOO_DOMAIN=$DOMAIN_VALUE
ODOO_DB_NAME=odoo_sa_full
POSTGRES_USER=odoo
POSTGRES_PASSWORD=$(openssl rand -hex 32)
ODOO_MASTER_PASSWORD=$(openssl rand -hex 32)
ODOO_ADMIN_PASSWORD=$(openssl rand -hex 32)
CERTBOT_EMAIL=$EMAIL_VALUE
EOF
  chmod 600 "$ENV_FILE"
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a
: "${ODOO_DOMAIN:?Set ODOO_DOMAIN in deploy/.env}"
: "${ODOO_DB_NAME:?Set ODOO_DB_NAME in deploy/.env}"
: "${POSTGRES_USER:?Set POSTGRES_USER in deploy/.env}"
: "${POSTGRES_PASSWORD:?Set POSTGRES_PASSWORD in deploy/.env}"
: "${ODOO_MASTER_PASSWORD:?Set ODOO_MASTER_PASSWORD in deploy/.env}"
: "${ODOO_ADMIN_PASSWORD:?Set ODOO_ADMIN_PASSWORD in deploy/.env}"
: "${CERTBOT_EMAIL:?Set CERTBOT_EMAIL in deploy/.env}"
if [[ "$ODOO_DB_NAME" != odoo_sa_full ]]; then
  echo "This deployment config is pinned to database odoo_sa_full." >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl openssl ufw certbot gnupg

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  ARCH="$(dpkg --print-architecture)"
  CODENAME="$(. /etc/os-release && echo "$VERSION_CODENAME")"
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu %s stable\n' \
    "$ARCH" "$CODENAME" > /etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker

# Keep SSH reachable, including a nonstandard port used by the current SSH session.
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
if [[ -n "${SSH_CONNECTION:-}" ]]; then
  read -r _ssh_client _ssh_client_port _ssh_server _ssh_server_port <<< "$SSH_CONNECTION"
  if [[ "${_ssh_server_port:-}" =~ ^[0-9]+$ ]]; then
    ufw allow "${_ssh_server_port}/tcp"
  fi
fi
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

PUBLIC_IPV4="$(curl -4fsS --max-time 15 https://api.ipify.org)"
if ! getent ahostsv4 "$ODOO_DOMAIN" | awk '{print $1}' | grep -Fxq "$PUBLIC_IPV4"; then
  echo "DNS for $ODOO_DOMAIN must have an A record pointing to this VPS ($PUBLIC_IPV4) before Let's Encrypt can issue a certificate." >&2
  exit 1
fi

# Use the host Certbot renewal timer. Renewals stop Nginx briefly so the
# standalone HTTP-01 challenge can bind port 80, then bring Nginx back up.
install -d -m 0755 /etc/letsencrypt/renewal-hooks/pre /etc/letsencrypt/renewal-hooks/post
cat > /etc/letsencrypt/renewal-hooks/pre/odoo-stop-nginx <<EOF
#!/bin/sh
docker compose --project-directory "$SCRIPT_DIR" --env-file "$ENV_FILE" -f "$SCRIPT_DIR/docker-compose.yml" stop nginx || true
EOF
cat > /etc/letsencrypt/renewal-hooks/post/odoo-start-nginx <<EOF
#!/bin/sh
docker compose --project-directory "$SCRIPT_DIR" --env-file "$ENV_FILE" -f "$SCRIPT_DIR/docker-compose.yml" up -d nginx || true
EOF
chmod 0755 /etc/letsencrypt/renewal-hooks/pre/odoo-stop-nginx /etc/letsencrypt/renewal-hooks/post/odoo-start-nginx

if [[ ! -s "/etc/letsencrypt/live/$ODOO_DOMAIN/fullchain.pem" ]]; then
  certbot certonly --standalone --non-interactive --agree-tos \
    --email "$CERTBOT_EMAIL" --preferred-challenges http -d "$ODOO_DOMAIN"
fi

COMPOSE=(docker compose --project-directory "$SCRIPT_DIR" --env-file "$ENV_FILE" -f "$SCRIPT_DIR/docker-compose.yml")
"${COMPOSE[@]}" build odoo
"${COMPOSE[@]}" up -d db

ready=0
for _ in $(seq 1 60); do
  if "${COMPOSE[@]}" exec -T db pg_isready -U "$POSTGRES_USER" -d postgres >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
if [[ $ready -ne 1 ]]; then
  echo "PostgreSQL did not become ready." >&2
  "${COMPOSE[@]}" logs --tail=100 db >&2
  exit 1
fi

DB_EXISTS="$("${COMPOSE[@]}" exec -T db psql -U "$POSTGRES_USER" -d postgres -Atqc \
  "SELECT 1 FROM pg_database WHERE datname = '$ODOO_DB_NAME'")"
if [[ "$DB_EXISTS" != 1 ]]; then
  "${COMPOSE[@]}" exec -T db createdb -U "$POSTGRES_USER" -d postgres "$ODOO_DB_NAME"
  echo "Initializing the empty production database (without demo data)..."
  "${COMPOSE[@]}" run --rm --no-deps odoo --stop-after-init \
    --without-demo=all --load-language=ar_001 --init=base -d "$ODOO_DB_NAME"

  echo "Setting Saudi company country and SAR currency before accounting modules..."
  "${COMPOSE[@]}" run --rm -T --no-deps odoo shell -d "$ODOO_DB_NAME" --no-http <<'PY'
country = env['res.country'].search([('code', '=', 'SA')], limit=1)
currency = env['res.currency'].search([('name', '=', 'SAR')], limit=1)
assert country and currency, 'Saudi Arabia or SAR is missing from base data'
company = env.company
company.partner_id.write({'country_id': country.id})
company.write({'currency_id': currency.id, 'name': 'Saudi Arabia ERP'})
env.cr.commit()
print('Company configured for Saudi Arabia / SAR')
PY

  MODULES="sale_management,crm,account,stock,purchase,mrp,hr,project,website,website_sale,point_of_sale,l10n_sa,l10n_sa_edi,l10n_sa_pos,l10n_sa_edi_pos,l10n_gcc_invoice,l10n_gcc_invoice_stock_account,l10n_gcc_pos,custom_erp_core"
  echo "Installing ERP apps and Saudi/GCC localization modules without demos..."
  "${COMPOSE[@]}" run --rm --no-deps odoo --stop-after-init \
    --without-demo=all --load-language=ar_001 --init="$MODULES" -d "$ODOO_DB_NAME"

  echo "Setting the production admin password and Arabic user language..."
  "${COMPOSE[@]}" run --rm -T --no-deps odoo shell -d "$ODOO_DB_NAME" --no-http <<'PY'
import os
admin = env.ref('base.user_admin')
company = env.company
admin.partner_id.write({'lang': 'ar_001'})
admin.write({
    'password': os.environ['ODOO_ADMIN_PASSWORD'],
    'company_id': company.id,
    'company_ids': [(6, 0, [company.id])],
})
env.cr.commit()
print('Admin language set to Arabic; generated login password applied')
PY
else
  echo "Database $ODOO_DB_NAME already exists; leaving its data and credentials unchanged."
fi

"${COMPOSE[@]}" up -d
"${COMPOSE[@]}" ps
if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files certbot.timer --no-legend | grep -q certbot.timer; then
  systemctl enable --now certbot.timer || true
fi

cat <<EOF

Deployment complete.
URL: https://$ODOO_DOMAIN
Database: $ODOO_DB_NAME
Admin username: admin
Admin password: stored in $ENV_FILE (mode 600)
To display the generated admin password: sed -n 's/^ODOO_ADMIN_PASSWORD=//p' '$ENV_FILE'
The database manager is disabled and PostgreSQL is not published to the Internet.
EOF

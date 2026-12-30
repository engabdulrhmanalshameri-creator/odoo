#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
DB_NAME="odoo_sa_full"
SECRETS_FILE="$ROOT/.odoo-codespaces-secrets"
DATA_DIR="$ROOT/.odoo-data"

# Native libraries required by Odoo's Python packages (lxml, Pillow, LDAP,
# PostgreSQL bindings, and image/PDF support).
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  build-essential curl libatlas-base-dev libffi-dev libfreetype6-dev \
  libfribidi-dev libharfbuzz-dev libjpeg-dev libldap2-dev liblcms2-dev \
  libopenjp2-7-dev libpq-dev libsasl2-dev libssl-dev libtiff-dev \
  libwebp-dev libxcb1-dev libxml2-dev libxslt1-dev libzip-dev zlib1g-dev

python3 -m venv .venv
# shellcheck disable=SC1091
source .venv/bin/activate
python -m pip install --upgrade pip wheel
python -m pip install -r requirements.txt
npm install --prefix "$ROOT/.npm-global" rtlcss
export PATH="$ROOT/.npm-global/node_modules/.bin:$PATH"

sudo service postgresql start
for attempt in $(seq 1 30); do
  if pg_isready -h 127.0.0.1 -p 5432 >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
pg_isready -h 127.0.0.1 -p 5432

DB_EXISTS="$(sudo -u postgres psql -XAt -d postgres \
  -c "SELECT 1 FROM pg_database WHERE datname = '${DB_NAME}'")"
if [[ -f "$SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi

ODOO_MASTER_PASSWORD="${ODOO_MASTER_PASSWORD:-$(openssl rand -hex 32)}"
ODOO_DB_PASSWORD="${ODOO_DB_PASSWORD:-$(openssl rand -hex 24)}"
ODOO_ADMIN_PASSWORD="${ODOO_ADMIN_PASSWORD:-}"
if [[ "$DB_EXISTS" != "1" && -z "$ODOO_ADMIN_PASSWORD" ]]; then
  ODOO_ADMIN_PASSWORD="$(openssl rand -hex 24)"
fi
if [[ "$DB_EXISTS" == "1" && ! -f "$SECRETS_FILE" ]]; then
  echo "WARNING: Existing database found but local credentials file is missing; the Odoo admin password cannot be recovered from Odoo." >&2
fi
umask 077
printf 'ODOO_MASTER_PASSWORD=%s\nODOO_ADMIN_PASSWORD=%s\nODOO_DB_PASSWORD=%s\n' \
  "$ODOO_MASTER_PASSWORD" "$ODOO_ADMIN_PASSWORD" "$ODOO_DB_PASSWORD" \
  > "$SECRETS_FILE"
chmod 600 "$SECRETS_FILE"

if sudo -u postgres psql -XAt -d postgres -c "SELECT 1 FROM pg_roles WHERE rolname = 'odoo'" | grep -qx 1; then
  sudo -u postgres psql -v ON_ERROR_STOP=1 -c \
    "ALTER ROLE odoo WITH LOGIN SUPERUSER CREATEDB PASSWORD '${ODOO_DB_PASSWORD}'"
else
  sudo -u postgres psql -v ON_ERROR_STOP=1 -c \
    "CREATE ROLE odoo WITH LOGIN SUPERUSER CREATEDB PASSWORD '${ODOO_DB_PASSWORD}'"
fi

mkdir -p "$DATA_DIR"
cat > "$ROOT/odoo.conf" <<EOF
[options]
admin_passwd = ${ODOO_MASTER_PASSWORD}
addons_path = addons,custom_addons
db_host = 127.0.0.1
db_port = 5432
db_user = odoo
db_password = ${ODOO_DB_PASSWORD}
dbfilter = ^${DB_NAME}$
list_db = False
proxy_mode = True
http_interface = 0.0.0.0
http_port = 8069
limit_time_cpu = 600
limit_time_real = 1200
max_cron_threads = 1
workers = 0
data_dir = ${DATA_DIR}
EOF

if [[ "$DB_EXISTS" == "1" ]]; then
  echo "Database ${DB_NAME} already exists; skipping initialization and module installation."
  exit 0
fi

./odoo-bin db -c odoo.conf init "$DB_NAME" \
  --with-demo --language ar_001 --username admin \
  --password "$ODOO_ADMIN_PASSWORD" --country SA

MODULES=(
  sale_management crm account stock purchase mrp hr project website website_sale
  point_of_sale l10n_sa l10n_sa_edi l10n_sa_pos l10n_sa_edi_pos
  l10n_gcc_invoice l10n_gcc_invoice_stock_account l10n_gcc_pos custom_erp_core
)
./odoo-bin module install -c odoo.conf -d "$DB_NAME" "${MODULES[@]}"
./odoo-bin module force-demo -c odoo.conf -d "$DB_NAME"

./odoo-bin shell -c odoo.conf -d "$DB_NAME" --no-http <<'PY'
company = env.company
sar = env['res.currency'].search([('name', '=', 'SAR')], limit=1)
if not sar:
    raise RuntimeError('Saudi Riyal currency (SAR) is unavailable after localization setup')
company.write({'currency_id': sar.id})
env.ref('base.user_admin').write({'lang': 'ar_001'})
env.cr.commit()
print('Configured Arabic admin language and SAR company currency.')
PY

cat <<EOF
Codespaces Odoo bootstrap complete.
Database: ${DB_NAME}
Login: admin
The randomly generated admin and master passwords are in:
  ${SECRETS_FILE}
That local secrets file is ignored by git; do not share it.
EOF

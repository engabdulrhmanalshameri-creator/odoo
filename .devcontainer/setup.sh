#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
DB_NAME="odoo_sa_full"
SECRETS_FILE="$ROOT/.odoo-codespaces-secrets"
DATA_DIR="$ROOT/.odoo-data"

python3 -m venv .venv
# shellcheck disable=SC1091
source .venv/bin/activate
python -m pip install --upgrade pip wheel
python -m pip install -r requirements.txt

mkdir -p "$DATA_DIR"

DB_EXISTS="$(psql -XAt -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d postgres \
  -c "SELECT 1 FROM pg_database WHERE datname = '${DB_NAME}'")"

if [[ ! -f "$SECRETS_FILE" && "$DB_EXISTS" != "1" ]]; then
  umask 077
  printf 'ODOO_MASTER_PASSWORD=%s\nODOO_ADMIN_PASSWORD=%s\n' \
    "$(openssl rand -hex 32)" "$(openssl rand -hex 24)" > "$SECRETS_FILE"
fi

if [[ -f "$SECRETS_FILE" ]]; then
  # This file is ignored by the repository's dotfile ignore rule.
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
else
  ODOO_MASTER_PASSWORD="$(openssl rand -hex 32)"
  ODOO_ADMIN_PASSWORD=""
  echo "WARNING: Existing database found but local credential file is missing; the admin password cannot be recovered from Odoo." >&2
fi

# Generate a Codespaces-only config at runtime; the root odoo.conf is gitignored.
cat > "$ROOT/odoo.conf" <<EOF
[options]
admin_passwd = ${ODOO_MASTER_PASSWORD}
addons_path = addons,custom_addons
db_host = ${PGHOST}
db_port = ${PGPORT}
db_user = ${PGUSER}
db_password = ${PGPASSWORD}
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
  echo "Database ${DB_NAME} already exists; skipping database initialization and module installation."
  exit 0
fi

if [[ -z "$ODOO_ADMIN_PASSWORD" ]]; then
  echo "ERROR: Admin password was not generated; refusing to initialize a database without credentials." >&2
  exit 1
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

#!/bin/sh
set -eu

: "${ODOO_DB_NAME:?ODOO_DB_NAME is required}"
: "${ODOO_MASTER_PASSWORD:?ODOO_MASTER_PASSWORD is required}"
: "${POSTGRES_USER:?POSTGRES_USER is required}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}"

mkdir -p /run/odoo
umask 077
envsubst '${ODOO_MASTER_PASSWORD} ${POSTGRES_USER} ${POSTGRES_PASSWORD} ${ODOO_DB_NAME}' \
  < /etc/odoo/odoo.prod.conf > /run/odoo/odoo.conf

if [ "${1:-}" = "shell" ] || [ "${1:-}" = "db" ] || [ "${1:-}" = "module" ]; then
  command_name="$1"
  shift
  exec python3 /opt/odoo/odoo-bin "$command_name" -c /run/odoo/odoo.conf "$@"
fi

exec python3 /opt/odoo/odoo-bin -c /run/odoo/odoo.conf "$@"

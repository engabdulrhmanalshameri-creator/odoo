#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/odoo}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
[[ -r "$ENV_FILE" ]] || { echo "Missing $ENV_FILE" >&2; exit 1; }
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

COMPOSE=(docker compose --project-directory "$SCRIPT_DIR" --env-file "$ENV_FILE" -f "$SCRIPT_DIR/docker-compose.yml")
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
DB_FILE="$BACKUP_DIR/${ODOO_DB_NAME}_${STAMP}.dump"
FILESTORE_FILE="$BACKUP_DIR/${ODOO_DB_NAME}_${STAMP}_filestore.tar.gz"
mkdir -p "$BACKUP_DIR"
chmod 0700 "$BACKUP_DIR"
umask 077

stopped=0
restart_odoo() {
  if [[ $stopped -eq 1 ]]; then
    "${COMPOSE[@]}" start odoo >/dev/null || true
  fi
}
trap restart_odoo EXIT

"${COMPOSE[@]}" stop odoo
stopped=1
"${COMPOSE[@]}" exec -T db pg_dump -U "$POSTGRES_USER" -d "$ODOO_DB_NAME" -Fc > "$DB_FILE.tmp"
"${COMPOSE[@]}" run --rm -T --no-deps --entrypoint tar odoo \
  -czf - -C /var/lib/odoo/filestore "$ODOO_DB_NAME" > "$FILESTORE_FILE.tmp"
mv "$DB_FILE.tmp" "$DB_FILE"
mv "$FILESTORE_FILE.tmp" "$FILESTORE_FILE"
sha256sum "$DB_FILE" "$FILESTORE_FILE" > "$BACKUP_DIR/${ODOO_DB_NAME}_${STAMP}.sha256"
find "$BACKUP_DIR" -type f -mtime "+$RETENTION_DAYS" -delete

printf 'Created backups:\n%s\n%s\n' "$DB_FILE" "$FILESTORE_FILE"

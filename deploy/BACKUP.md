# Odoo backups

The PostgreSQL database and Odoo filestore must be restored as a pair. `deploy/scripts/backup.sh` briefly stops Odoo to keep the database and filestore consistent, writes a PostgreSQL custom-format dump and a filestore archive, stores checksums, then restarts Odoo. Backups are private files with a default 14-day retention period.

## Run a backup manually

From the repository root on the VPS:

```bash
sudo BACKUP_DIR=/var/backups/odoo RETENTION_DAYS=14 bash deploy/scripts/backup.sh
```

The output directory is created with mode `0700`. Keep a second copy off the VPS. A local backup cannot protect against loss of the server or its attached disk.

## Schedule a daily backup

Install this cron entry as root with `sudo crontab -e`. It runs at 02:15 UTC and prevents overlapping runs:

```cron
15 2 * * * /usr/bin/flock -n /run/lock/odoo-backup.lock /bin/bash /opt/odoo/deploy/scripts/backup.sh >> /var/log/odoo-backup.log 2>&1
```

If the repository is not at `/opt/odoo`, replace that path with the actual clone location. Test the cron command once manually and confirm that both the `.dump` and `_filestore.tar.gz` files appear under `/var/backups/odoo`.

## Restore a backup

Restore during a maintenance window. Replace the two filenames below with a matching database dump and filestore archive from the same UTC timestamp. The commands assume the repository is at `/opt/odoo`.

```bash
cd /opt/odoo/deploy
set -a; source .env; set +a
COMPOSE=(docker compose --project-directory "$PWD" --env-file "$PWD/.env" -f "$PWD/docker-compose.yml")
DB_DUMP=/var/backups/odoo/odoo_sa_full_YYYYMMDDTHHMMSSZ.dump
FILESTORE_TAR=/var/backups/odoo/odoo_sa_full_YYYYMMDDTHHMMSSZ_filestore.tar.gz

"${COMPOSE[@]}" stop odoo
"${COMPOSE[@]}" exec -T db dropdb -U "$POSTGRES_USER" -d postgres --if-exists "$ODOO_DB_NAME"
"${COMPOSE[@]}" exec -T db createdb -U "$POSTGRES_USER" -d postgres "$ODOO_DB_NAME"
cat "$DB_DUMP" | "${COMPOSE[@]}" exec -T db pg_restore -U "$POSTGRES_USER" -d "$ODOO_DB_NAME" --no-owner
cat "$FILESTORE_TAR" | "${COMPOSE[@]}" run --rm -T --no-deps --entrypoint tar odoo -xzf - -C /var/lib/odoo/filestore
"${COMPOSE[@]}" up -d
```

Verify the Odoo login page and review `docker compose logs --tail=100 odoo` after restoring. Do not restore only one half of a backup pair.

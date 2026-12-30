#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export PATH="$ROOT/.npm-global/node_modules/.bin:$PATH"

if [[ ! -x "$ROOT/.venv/bin/python" || ! -f "$ROOT/odoo.conf" ]]; then
  echo "Odoo setup is incomplete. Rebuild the Codespace or run bash .devcontainer/setup.sh." >&2
  exit 1
fi

sudo service postgresql start
for attempt in $(seq 1 30); do
  if pg_isready -h 127.0.0.1 -p 5432 >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
pg_isready -h 127.0.0.1 -p 5432

if ! curl -fsS -o /dev/null http://127.0.0.1:8069/web/login 2>/dev/null; then
  # shellcheck disable=SC1091
  source .venv/bin/activate
  nohup ./odoo-bin -c odoo.conf -d odoo_sa_full --http-port=8069 --proxy-mode \
    > /tmp/odoo-codespaces.log 2>&1 &
  echo "$!" > /tmp/odoo-codespaces.pid
fi

# GitHub's documented devcontainer port attributes do not include visibility.
# Reapply public visibility via the supported GitHub CLI on each Codespace start.
if [[ -n "${CODESPACE_NAME:-}" ]] && command -v gh >/dev/null 2>&1; then
  (
    for attempt in $(seq 1 24); do
      if gh codespace ports visibility 8069:public --codespace "$CODESPACE_NAME" \
        >/tmp/odoo-codespaces-port-visibility.log 2>&1; then
        echo "Requested public visibility for Codespaces port 8069."
        exit 0
      fi
      sleep 5
    done
    echo "Could not set port 8069 public automatically. In the Codespaces PORTS tab, set 8069 to Public." >&2
    cat /tmp/odoo-codespaces-port-visibility.log >&2 || true
  ) >> /tmp/odoo-codespaces.log 2>&1 &
fi

for attempt in $(seq 1 60); do
  status="$(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:8069/web/login 2>/dev/null || true)"
  if [[ "$status" == "200" || "$status" == "303" ]]; then
    echo "Odoo is responding on port 8069 (HTTP ${status}); Codespaces provides the HTTPS URL in the PORTS tab."
    exit 0
  fi
  sleep 2
done

echo "Odoo did not respond on port 8069 within 120 seconds. Recent log output:" >&2
tail -80 /tmp/odoo-codespaces.log >&2 || true
exit 1

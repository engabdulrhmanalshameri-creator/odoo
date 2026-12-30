# Deploy Odoo 20.0 on an Ubuntu VPS

This stack deploys the checked-out Odoo 20.0 source, `custom_erp_core`, Saudi localization, and the requested business apps. It uses PostgreSQL 16, Nginx, Let's Encrypt, Docker Compose, a persistent PostgreSQL volume, and a persistent Odoo filestore volume. Production initialization does not load demo data.

## Before running the installer

1. Provision an Ubuntu 22.04 or 24.04 VPS. Allow inbound SSH, HTTP, and HTTPS in both the provider firewall and the host firewall. A 4 GB RAM VPS is a practical starting point for four Odoo workers and PostgreSQL.
2. Point an A record for your ERP hostname to the VPS public IPv4 address. The installer checks this before requesting a certificate.
3. Clone the `20.0` branch and run the installer as a sudo-capable user:

   ```bash
   git clone --branch 20.0 --depth 1 https://github.com/engabdulrhmanalshameri-creator/odoo.git
   cd odoo
   sudo bash deploy/deploy.sh
   ```

The script installs Docker Engine, the Compose plugin, UFW, and Certbot. It opens ports 22, 80, and 443. It obtains a Let's Encrypt certificate, builds the Odoo image, initializes the database in Arabic without demo data, sets the company to Saudi Arabia/SAR, installs the ERP modules, and starts the services. Certbot's systemd timer renews certificates; renewal hooks stop and restart Nginx for the standalone challenge.

The installer creates `deploy/.env` with mode 600. It contains generated PostgreSQL, Odoo master, and admin-user passwords. The admin login is `admin`. Retrieve the generated login password on the VPS with:

```bash
sudo sed -n 's/^ODOO_ADMIN_PASSWORD=//p' deploy/.env
```

Keep `deploy/.env` private and do not commit it. Change the admin password after the first login. PostgreSQL and Odoo application ports are not published to the public host; only Nginx ports 80 and 443 are exposed.

If the database already exists, the script leaves its data and credentials unchanged. Back it up before changing the code or Compose stack. See [BACKUP.md](BACKUP.md) for daily backup and restore steps.

## Useful commands

Run from the repository root:

```bash
cd deploy
docker compose --env-file .env ps
docker compose --env-file .env logs -f odoo nginx
docker compose --env-file .env pull db nginx
docker compose --env-file .env up -d --build
```

The app uses four HTTP workers and two cron threads. Adjust those values and the per-worker memory limits in `odoo.prod.conf` only after sizing the VPS for the added load.

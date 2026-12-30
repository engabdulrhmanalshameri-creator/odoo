FROM python:3.12-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    HOME=/var/lib/odoo

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl gettext-base nodejs npm \
    libfreetype6-dev libfribidi-dev libharfbuzz-dev libjpeg62-turbo-dev \
    liblcms2-dev libldap2-dev libopenjp2-7-dev libpq-dev libsasl2-dev \
    libtiff-dev libwebp-dev libxml2-dev libxslt1-dev zlib1g-dev \
    libfreetype6 libfribidi0 libharfbuzz0b libjpeg62-turbo liblcms2-2 \
    libldap-2.5-0 libopenjp2-7 libpq5 libsasl2-2 libtiff6 libwebp7 \
    libxml2 libxslt1.1 fonts-dejavu-core fonts-freefont-ttf fonts-noto-core \
    wkhtmltopdf \
    && npm install --global less rtlcss \
    && rm -rf /var/lib/apt/lists/* /root/.npm

WORKDIR /opt/odoo
COPY requirements.txt ./requirements.txt
RUN python3 -m pip install --upgrade pip setuptools wheel \
    && python3 -m pip install -r requirements.txt

COPY . /opt/odoo
COPY deploy/odoo.prod.conf /etc/odoo/odoo.prod.conf
COPY deploy/entrypoint.sh /usr/local/bin/odoo-container-entrypoint
RUN groupadd --system --gid 101 odoo \
    && useradd --system --uid 101 --gid odoo --home-dir /var/lib/odoo --shell /usr/sbin/nologin odoo \
    && mkdir -p /var/lib/odoo /run/odoo \
    && chown -R odoo:odoo /var/lib/odoo /run/odoo \
    && chmod 0755 /usr/local/bin/odoo-container-entrypoint

ENV ODOO_RC=/run/odoo/odoo.conf
USER odoo:odoo
EXPOSE 8069 8072
ENTRYPOINT ["/usr/local/bin/odoo-container-entrypoint"]
CMD ["--workers=4", "--max-cron-threads=2", "--gevent-port=8072"]

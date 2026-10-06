# iCool WordPress Base Image

Public, generic WordPress runtime for iCool Tech hosting: Nginx, PHP-FPM,
official WordPress Core, OPcache, Imagick, phpredis, WP-CLI and Composer.

This repository deliberately contains **only** the Base Image. It contains no
customer sites, domains, plugins, licences, backups, deployment templates or
production secrets.

## Published images

Images are published to GitHub Container Registry:

```text
ghcr.io/peter-icool/icool-wordpress-base-public:<version>-php8.3
ghcr.io/peter-icool/icool-wordpress-base-public:<version>-php8.4
```

For production, pin the tag and image digest. Never use `latest` or a floating
tag. PHP 8.3 is the stable baseline; test PHP 8.4 per site before upgrading.

## Runtime contract

- Nginx listens on `PORT` (default `8080`).
- Persistent WordPress Core: `/opt/icool/wordpress`
- Persistent `wp-content`: `/var/www/wp-content`
- Persistent technical logs: `/var/log/icool`
- Database settings: `WORDPRESS_DB_HOST`, `WORDPRESS_DB_NAME`,
  `WORDPRESS_DB_USER`, `WORDPRESS_DB_PASSWORD`
- Redis settings are optional: `WORDPRESS_REDIS_HOST`, `WORDPRESS_REDIS_PORT`,
  `WORDPRESS_REDIS_PASSWORD`, `WORDPRESS_REDIS_PREFIX`

Core and `wp-content` must use separate persistent volumes. The image never
contains a customer site or a commercial plugin.

## Local verification

```bash
./scripts/lint.sh
./tests/integration.sh 8.3
./tests/integration.sh 8.4
```

`docker-compose.yml` is local-test-only and uses deliberately non-production
placeholder credentials. Do not reuse them in deployment environments.

## Release

1. Update `VERSION`, `versions.env` and `CHANGELOG.md`.
2. Run lint plus both integration lines.
3. Commit the verified change to `main`.
4. Create an immutable `vX.Y.Z` tag. The release workflow publishes both PHP
   images and SBOM; Git identity and build provenance are disabled.

The release workflow rejects a tag that already exists in GHCR.

## Security reporting

Do not open public issues containing secrets. Report security concerns privately
to the repository owner.

## Zeabur deployment

Create an isolated project named `new-wordpress-site` with services `wordpress`,
`mariadb` and `redis`. Use the public image pinned by tag and digest; GHCR login
credentials are not required. PHP 8.3 remains the production baseline.

WordPress persistent volumes must be separate: `/opt/icool/wordpress`,
`/var/www/wp-content`, `/var/log/icool`. MariaDB uses `/var/lib/mysql`; Redis uses
`/data`. Keep database/cache traffic private and configure HTTP health `/readyz`.

Set these WordPress variables in Zeabur (source variables must be exposed by the
MariaDB/Redis services):

```dotenv
ICOOL_WP_CONFIG_WRITABLE=0
PORT=8080
WORDPRESS_AUTO_UPDATE_CORE=minor
WORDPRESS_DB_HOST=${MARIADB_HOST}:${MARIADB_PORT}
WORDPRESS_DB_NAME=${MARIADB_DATABASE}
WORDPRESS_DB_PASSWORD=${MARIADB_PASSWORD}
WORDPRESS_DB_USER=${MARIADB_USERNAME}
WORDPRESS_FORCE_SSL_ADMIN=1
WORDPRESS_FS_METHOD=direct
WORDPRESS_REDIS_DATABASE=0
WORDPRESS_REDIS_HOST=${REDIS_HOST}
WORDPRESS_REDIS_PASSWORD=${REDIS_PASSWORD}
WORDPRESS_REDIS_PORT=${REDIS_PORT}
WORDPRESS_REDIS_PREFIX=wordpress:
WP_ENVIRONMENT_TYPE=production
```

Add all eight `WORDPRESS_*_KEY` / `WORDPRESS_*_SALT` variables with different,
cryptographically random 64-character values: `AUTH_KEY`, `SECURE_AUTH_KEY`,
`LOGGED_IN_KEY`, `NONCE_KEY`, `AUTH_SALT`, `SECURE_AUTH_SALT`, `LOGGED_IN_SALT`,
`NONCE_SALT` (each prefixed with `WORDPRESS_`). Store values only in Zeabur.
Do not reuse `${PASSWORD}` for these eight values; it is shared within a service.
Preserve existing salts when upgrading an existing site.

MariaDB's Docker image expects `MARIADB_USER`; when exposing the dashboard alias
`MARIADB_USERNAME`, set `MARIADB_USER=${MARIADB_USERNAME}` on the MariaDB service.
Expose `MARIADB_HOST`, `MARIADB_PORT`, `MARIADB_DATABASE`, `MARIADB_USERNAME`,
`MARIADB_PASSWORD`, `REDIS_HOST`, `REDIS_PORT`, and `REDIS_PASSWORD` as appropriate.
Service names alone do not create these aliases.

MariaDB config `/etc/mysql/conf.d/99-custom.cnf`:

```ini
[mariadb]
max_allowed_packet=256M
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_520_ci
```

After an authorized MariaDB restart, verify the three server variables with SQL.
The `wordpress:` Redis prefix assumes this site's dedicated Redis service.
Install the free Redis Object Cache plugin and enable object cache after setup.

The nonstandard-port fix in this source tree is not yet published. Existing
`0.4.0` public images retain their original bytes; publish the fix under a new
version and update deployment digests after staging verification.

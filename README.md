# iCool WordPress Base Image

Public, generic WordPress runtime for iCool Tech hosting: Nginx, PHP-FPM,
official WordPress Core, OPcache, Imagick, phpredis, WP-CLI and Composer.

This repository deliberately contains **only** the Base Image. It contains no
customer sites, domains, plugins, licences, backups, deployment templates or
production secrets.

## Published images

Images are published to GitHub Container Registry:

```text
ghcr.io/peter-icool/icool-wordpress-base:<version>-php8.3
ghcr.io/peter-icool/icool-wordpress-base:<version>-php8.4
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
   images, SBOM and provenance.

The release workflow rejects a tag that already exists in GHCR.

## Security reporting

Do not open public issues containing secrets. Report security concerns privately
to the repository owner.

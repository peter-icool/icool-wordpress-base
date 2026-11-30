# iCool WordPress Base Image

Public, generic WordPress runtime for iCool Tech hosting: Nginx, PHP-FPM,
official WordPress Core, OPcache, Imagick, phpredis, WP-CLI and Composer.

This repository deliberately contains **only** the Base Image. It contains no
customer sites, domains, plugins, licences, backups, deployment templates or
production secrets.

## Published images

Images are published to GitHub Container Registry:

```text
ghcr.io/peter-icool/icool-wordpress-base-public:0.4.1-php8.3
ghcr.io/peter-icool/icool-wordpress-base-public:0.4.1-php8.4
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

## Source synchronization

The private release repository publishes both PHP image variants. This
repository is the public source snapshot for those images and is synchronized
after each release. The current snapshot corresponds to **0.4.1**. GitHub
Actions in this repository run CI only.

## Security reporting

Do not open public issues containing secrets. Report security concerns privately
to the repository owner.

## Deploy on Hostinger

Use a Hostinger VPS running Coolify. In a Coolify Docker Compose service, use
the published WordPress image pinned by tag and digest, with MariaDB and
optional Redis on the private Compose network. Route the public HTTPS domain
to WordPress's internal port `8080` and keep the database and cache ports private.

Use the separate WordPress volumes listed under Runtime contract and give each
data service its own persistent volume. Set `WORDPRESS_HOME` and
`WORDPRESS_SITEURL` to the canonical HTTPS URL. Store database credentials and
WordPress keys and salts in Coolify environment variables. After deploying,
check that `/readyz` returns `200` and that the homepage and login open over HTTPS.

[Hostinger VPS setup](https://www.hostinger.com/support/9615197-how-to-use-the-coolify-vps-template-at-hostinger/) · [Coolify Docker Compose configuration](https://coolify.io/docs/services/configuration/docker-compose)

# Base Image Changelog

## [Unreleased]

## [0.6.1] - 2026-12-04

### Fixed

- Hand back to `www-data` on every start the folders at the top level of `wp-content` and the year and month folders of `uploads` that are not owned by `www-data`, and log how many were changed. A process running as root, such as WP-CLI started with `--allow-root`, could leave for example `uploads/2026/11` owned by root, and every later upload into it failed, because the full ownership repair runs only on the first start. Deeper folders and files are not checked, so start-up time does not grow with the number of uploads.

## [0.6.0] - 2026-12-02

### Changed

- Build on `wordpress:7.1.5-php8.4-fpm` (PHP 8.4.28) instead of `wordpress:7.0.2-php8.4-fpm` (0.5.1 shipped PHP 8.4.23). The upstream 7.0 line has not been rebuilt since 2026-08-13; the 7.1.5 tag was rebuilt on 2026-11-29.
- An empty Core volume is now seeded with WordPress 7.1.5. A Core volume that already holds WordPress is never overwritten, so existing sites keep their Core version and only receive the new PHP build; the installed Debian packages are the same as in 0.5.1.
- The build still installs pending Debian security updates (`apt-get upgrade`), because upstream tags are rebuilt only occasionally.

## [0.5.1] - 2026-12-01

### Security

- Install pending Debian 13 security updates at build time (`apt-get upgrade`). The pinned `wordpress:7.0.2-php8.4-fpm` tag is no longer rebuilt upstream, and a Trivy scan of 0.5.0 found 9 critical package vulnerabilities with Debian fixes available (perl, ImageMagick, libraw, libbrotli, glib). WordPress Core, PHP and the other pins are unchanged.

## [0.5.0] - 2026-12-01

### Changed

- **Breaking:** the content volume now mounts at `/var/www/site-data` instead of `/var/www/wp-content`. It holds `wp-content/` and the new private storage directory `wpmh-private/` (`0700 www-data:www-data`) as siblings on one mount; startup refuses separate mounts, anything mounted at or below `wp-content/plugins`, and a `wp-content` or `wpmh-private` that is a symlink. The Core symlink, readiness check, compose file and tests follow the new path. Existing sites must move their content into the new volume before starting this image.
- Startup also refuses to run when `/var/www/site-data` is not itself a mount point (exit code 65), so a platform that mounts no volume there cannot silently keep site data on the container filesystem.
- An unusable `WPMH_AGENT_SECRET_FILE` (missing, empty or not readable by `www-data`) is reported once in the startup log instead of once per request in the PHP error log. The constant stays undefined and the site still starts.
- A Core volume from 0.4.x has its `wp-content` symlink re-pointed automatically. If the new content directory is empty at that moment, startup aborts with exit code 65 and leaves both volumes untouched instead of seeding a blank `wp-content`. Unknown symlink targets still abort.

### Added

- Write the effective PHP-FPM `request_terminate_timeout` in whole seconds to `/run/icool/fpm-runtime.json` and define `ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC` from it. Values above PHP-FPM's signed 32-bit range of seconds are rejected.
- Define `WPMH_PRIVATE_STORAGE_DIR`, `WPMH_AGENT_SECRET` (from `WPMH_AGENT_SECRET_FILE` first) and `WPMH_ALLOWED_HUB_IP` from optional environment variables; nothing is defined when they are unset and the image ships no values.
- Mount a read-only tmpfs over the inherited `/var/www/html` volume path in the local compose file so Docker creates no anonymous volume.
- Add `tests/site-data-layout.sh`: layout, permissions, single-mount check, runtime file, agent settings and the three Core-symlink migration outcomes, with an optional real upgrade and rollback against a 0.4.x image.

### Removed

- Remove the Apache command compatibility shim: `docker-entrypoint.sh apache2-foreground` is no longer translated to the managed startup and the `/usr/local/bin/apache2-foreground` symlink is gone. The entrypoint still routes the official image's `docker-entrypoint.sh php-fpm` form to `icool-startup`; platforms must run the image's default command. Integration and smoke coverage updated accordingly.
- Remove the PHP 8.3 build: the `WORDPRESS_IMAGE_PHP83` pin, the 8.3 CI and publish matrix entries and the `integration.sh 8.3` option are gone; Dockerfile and compose defaults now target the pinned `wordpress:7.0.2-php8.4-fpm` image.

## [0.4.1] - 2026-11-20

### Fixed

- Set `absolute_redirect off` in the Nginx server block so directory-slash redirects (for example `/wp-admin` → `/wp-admin/`) use a relative `Location` instead of leaking the container's own `http` scheme and port `8080` behind a TLS proxy; add integration coverage for `/wp-admin` and `/wp-content`.
- Preserve a validated Host port for PHP while retaining the normalized-host fallback for mismatched absolute-form requests; add homepage and authority regression coverage.
- Publish future releases to `icool-wordpress-base-public`.
- Remove the private source URL from image labels and disable publication of build provenance and GitHub build attestations; retain SBOMs and add a lint guard for publication privacy. Existing published artifacts are unchanged.

## [0.4.0] - 2026-08-12

### Added

- Render validated PHP-FPM and OPcache runtime configuration from generic `PHP_FPM_*` and `PHP_OPCACHE_*` environment variables at container startup, with safe 12-worker defaults and concise non-secret startup summaries.
- Add PHP-FPM slow-log controls, persistent `slow.log` rotation and local-only FPM status, FPM ping and dynamic PHP health endpoints.
- Expand Docker health checks and integration coverage for FPM settings, invalid input rejection, OPcache overrides, localhost-only observability endpoints and 12 concurrent dynamic PHP requests.

### Changed

- Replace the previous cgroup-derived four-worker baseline with explicit per-deployment sizing guidance; legacy numeric `ICOOL_FPM_*` values remain a compatibility fallback when the corresponding `PHP_FPM_*` value is absent.

## [0.3.2] - 2026-07-24

### Fixed

- Tolerate Zeabur services that override the image startup with the official WordPress Apache command by translating `docker-entrypoint.sh apache2-foreground` to the managed Nginx and PHP-FPM startup.
- Publish an explicit non-empty `ENTRYPOINT` and `CMD` contract, with regression coverage for both normal Docker startup and the observed Zeabur override.

## [0.3.1] - 2026-07-23

### Added

- Add validated `ICOOL_WP_CONFIG_WRITABLE` handling, writable-config persistence coverage and a deterministic return to the locked platform-managed configuration.

## [0.3.0] - 2026-07-22

### Added

- Add a writable persistent Core contract at `/opt/icool/wordpress`, initialize empty Volumes from an official seed and preserve existing Core across container recreation.
- Default `WORDPRESS_AUTO_UPDATE_CORE` to `minor`, validate supported values and include Core writability in readiness checks.
- Add integration coverage for direct Core writes/deletes, managed config restoration and Core/content/log persistence after forced container recreation.
- Persist Nginx and PHP-FPM access/error logs under `/var/log/icool` while retaining stdout/stderr output for platform streaming.
- Rotate technical logs daily with a 35-day default, reject retention below 30 days, and verify rotation plus restart persistence in integration tests.

### Changed

- Update the official WordPress Core seed from 7.0.1 to 7.0.2 on PHP 8.3 and PHP 8.4.
- Separate the Base Image/runtime lifecycle from each site's persistent WordPress Core lifecycle.

## [0.2.1] - 2026-07-14

### Added

- `WORDPRESS_FS_METHOD` with a validated `direct` default for persistent `wp-content` management.
- Integration coverage for direct WordPress filesystem writes/deletes and MariaDB's 256 MB packet limit.

### Changed

- Local MariaDB now starts with `max_allowed_packet=256M` to match the Zeabur deployment recommendation.
- Refresh both official WordPress support-line digests to the 2026-07-14 rebuilds before publishing the immutable release.
- Record the v0.2.1 vulnerability baseline and the operational constraints for unresolved upstream findings.

## [0.2.0] - 2026-07-14

### Added

- Zeabur `PORT` rendering with a safe `8080` default.
- Dependency-aware `/readyz` checks for MariaDB, configured Redis and writable `wp-content`.
- Cgroup-aware PHP-FPM worker sizing with explicit override and safety-cap variables.
- Request IDs and latency fields in Nginx access logs.

### Changed

- Docker liveness checks now use `/healthz`; deployment readiness remains `/readyz`.
- GitHub artifact attestations are skipped for private repositories while BuildKit provenance and SBOM remain enabled.

## [0.1.0] - 2026-07-14

### Added

- WordPress 7.0.1 on official PHP-FPM 8.3 and 8.4 images.
- Nginx, OPcache tuning, Imagick, phpredis, WP-CLI and Composer.
- Image-owned WordPress Core with persistent `/var/www/wp-content`.
- Liveness/readiness checks and configurable PHP-FPM process limits.

# Base Image Changelog

## [Unreleased]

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

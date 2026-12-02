#!/usr/bin/env bash
set -Eeuo pipefail

image="${1:-}"
if [[ -z "$image" ]]; then
  printf 'Usage: %s IMAGE\n' "$0" >&2
  exit 64
fi

docker run --rm --entrypoint php "$image" -r '
$required = ["imagick", "redis", "Zend OPcache"];
foreach ($required as $extension) {
    if (!extension_loaded($extension)) {
        fwrite(STDERR, "missing extension: {$extension}\n");
        exit(1);
    }
}
$expected = [
    "memory_limit" => "512M",
    "upload_max_filesize" => "512M",
    "post_max_size" => "512M",
];
foreach ($expected as $setting => $value) {
    if ((string) ini_get($setting) !== $value) {
        fwrite(STDERR, "unexpected {$setting}: " . ini_get($setting) . "\n");
        exit(1);
    }
}
if (phpversion("redis") !== "6.3.0") {
    fwrite(STDERR, "unexpected phpredis version: " . phpversion("redis") . "\n");
    exit(1);
}
'

docker run --rm --entrypoint sh "$image" -ec '
  test -f /opt/icool/wordpress/wp-includes/version.php
  test -f /usr/local/share/icool-wordpress-core-seed/wp-includes/version.php
  test ! -e /usr/local/share/icool-wordpress-core-seed/wp-content
  test ! -e /usr/local/share/icool-wordpress-core-seed/wp-config-docker.php
  test -f /opt/icool/wordpress/.icool-core-volume-v1
  test -L /opt/icool/wordpress/wp-content
  test "$(readlink /opt/icool/wordpress/wp-content)" = /var/www/site-data/wp-content
  test "$(stat -c "%a %U:%G" /var/www/site-data/wpmh-private)" = "700 www-data:www-data"
  test -d /run/icool
  command -v findmnt >/dev/null
  test ! -e /usr/local/share/icool-wp-content-seed/plugins/elementor-pro
  test ! -e /usr/local/share/icool-wp-content-seed/plugins/admin-site-enhancements-pro
  command -v logrotate >/dev/null
  test -f /etc/logrotate.d/icool-wordpress.template
  test -d /var/log/icool/nginx
  test -d /var/log/icool/php
  test -f /var/log/icool/php/slow.log
  grep -q "access_log /dev/stdout main;" /etc/nginx/nginx.conf
  grep -q "access_log /var/log/icool/nginx/access.log main;" /etc/nginx/nginx.conf
  grep -q "error_log /dev/stderr warn;" /etc/nginx/nginx.conf
  grep -q "error_log /var/log/icool/nginx/error.log warn;" /etc/nginx/nginx.conf
  grep -q "^error_log = /var/log/icool/php/error.log$" /usr/local/etc/php/conf.d/zz-icool-php.ini
  grep -q "^access.log = /var/log/icool/php/access.log$" /usr/local/etc/php-fpm.d/zz-icool.conf.template
  grep -q "pm.status_path = /fpm-status" /usr/local/etc/php-fpm.d/zz-icool.conf.template
  grep -q "ping.path = /fpm-ping" /usr/local/etc/php-fpm.d/zz-icool.conf.template
  test -f /usr/local/share/icool/opcache-runtime.ini.template
  grep -q "__OPCACHE_MEMORY_CONSUMPTION__" /usr/local/share/icool/opcache-runtime.ini.template
  php -r '\''require "/usr/local/share/icool/wp-config-platform.php"; exit(FS_METHOD === "direct" && WP_AUTO_UPDATE_CORE === "minor" ? 0 : 1);'\''
  nginx -t
  php-fpm -t
  grep -q "listen 8080 default_server;" /etc/nginx/conf.d/default.conf
  php-fpm -i | grep -qx "max_execution_time => 300 => 300"
  wp --allow-root --info >/dev/null
  composer --version >/dev/null
'

declared_volumes="$(docker inspect --format '{{json .Config.Volumes}}' "$image")"
grep -Fq '"/opt/icool/wordpress"' <<<"$declared_volumes"
grep -Fq '"/var/www/site-data"' <<<"$declared_volumes"
if grep -Fq '"/var/www/wp-content"' <<<"$declared_volumes"; then
  printf 'The retired /var/www/wp-content volume is still declared\n' >&2
  exit 1
fi
grep -Fq '"/var/log/icool"' <<<"$declared_volumes"

entrypoint="$(docker inspect --format '{{json .Config.Entrypoint}}' "$image")"
command="$(docker inspect --format '{{json .Config.Cmd}}' "$image")"
test "$entrypoint" = '["/usr/bin/tini","--"]'
test "$command" = '["/usr/local/bin/icool-startup"]'

docker run --rm --entrypoint sh "$image" -ec '
  test -x /usr/local/bin/docker-entrypoint.sh
  test ! -e /usr/local/bin/apache2-foreground
'

docker run --rm \
  --env WORDPRESS_FS_METHOD=ftpext \
  --entrypoint php \
  "$image" \
  -r 'require "/usr/local/share/icool/wp-config-platform.php"; exit(FS_METHOD === "ftpext" ? 0 : 1);'

docker run --rm \
  --env WORDPRESS_AUTO_UPDATE_CORE=true \
  --entrypoint php \
  "$image" \
  -r 'require "/usr/local/share/icool/wp-config-platform.php"; exit(WP_AUTO_UPDATE_CORE === true ? 0 : 1);'

docker run --rm \
  --env WORDPRESS_AUTO_UPDATE_CORE=false \
  --entrypoint php \
  "$image" \
  -r 'require "/usr/local/share/icool/wp-config-platform.php"; exit(WP_AUTO_UPDATE_CORE === false ? 0 : 1);'

if docker run --rm \
  --env WORDPRESS_FS_METHOD=invalid \
  --entrypoint php \
  "$image" \
  -r 'require "/usr/local/share/icool/wp-config-platform.php";' \
  >/dev/null 2>&1; then
  printf 'Invalid WORDPRESS_FS_METHOD was accepted\n' >&2
  exit 1
fi

if docker run --rm \
  --env WORDPRESS_AUTO_UPDATE_CORE=major-only \
  --entrypoint php \
  "$image" \
  -r 'require "/usr/local/share/icool/wp-config-platform.php";' \
  >/dev/null 2>&1; then
  printf 'Invalid WORDPRESS_AUTO_UPDATE_CORE was accepted\n' >&2
  exit 1
fi

if docker run --rm \
  --env ICOOL_WP_CONFIG_WRITABLE=invalid \
  --env WORDPRESS_DB_HOST=127.0.0.1:3306 \
  --env WORDPRESS_DB_NAME=wordpress \
  --env WORDPRESS_DB_USER=wordpress \
  --env WORDPRESS_DB_PASSWORD=config-permission-probe \
  "$image" \
  >/dev/null 2>&1; then
  printf 'Invalid ICOOL_WP_CONFIG_WRITABLE was accepted\n' >&2
  exit 1
fi

if docker run --rm \
  --env ICOOL_LOG_RETENTION_DAYS=29 \
  --env WORDPRESS_DB_HOST=127.0.0.1:3306 \
  --env WORDPRESS_DB_NAME=wordpress \
  --env WORDPRESS_DB_USER=wordpress \
  --env WORDPRESS_DB_PASSWORD=retention-policy-probe \
  "$image" \
  >/dev/null 2>&1; then
  printf 'ICOOL_LOG_RETENTION_DAYS below 30 was accepted\n' >&2
  exit 1
fi

printf 'Image smoke checks passed: %s\n' "$image"

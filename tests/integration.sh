#!/usr/bin/env bash
set -Eeuo pipefail

php_line="${1:-8.4}"
case "$php_line" in
  8.4) image_variable="WORDPRESS_IMAGE_PHP84" ;;
  *) printf 'Usage: %s {8.4}\n' "$0" >&2; exit 64 ;;
esac

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
base_dir="$(cd "$script_dir/.." && pwd)"

set -a
# shellcheck disable=SC1091
source "$base_dir/versions.env"
set +a

export WORDPRESS_IMAGE="${!image_variable}"
export PHP_LINE="$php_line"
base_test_image="icool-wordpress-base:integration-${php_line//./}"
port_probe_id=""
custom_config_probe_id=""
concurrency_results=""
export ICOOL_WORDPRESS_IMAGE="$base_test_image"
export WORDPRESS_PORT="${WORDPRESS_PORT:-18080}"
export COMPOSE_PROJECT_NAME="icool-wp-${php_line//./}-$$"
export COMPOSE_PROGRESS="plain"

compose=(docker compose -f "$base_dir/docker-compose.yml")
network_override=""
if [[ -n "${ICOOL_TEST_SUBNET:-}" ]]; then
  [[ "$ICOOL_TEST_SUBNET" =~ ^[0-9.]+/[0-9]+$ ]] || { echo 'Invalid test subnet' >&2; exit 64; }
  network_override="$(mktemp)"
  printf 'networks:\n  default:\n    ipam:\n      config:\n        - subnet: %s\n' "$ICOOL_TEST_SUBNET" > "$network_override"
  compose+=(-f "$network_override")
fi

cleanup() {
  if [[ -n "$port_probe_id" ]]; then
    docker rm -f "$port_probe_id" >/dev/null 2>&1 || true
  fi
  if [[ -n "$custom_config_probe_id" ]]; then
    docker rm -f "$custom_config_probe_id" >/dev/null 2>&1 || true
  fi
  if [[ -n "$concurrency_results" ]]; then
    rm -rf "$concurrency_results"
  fi
  "${compose[@]}" down --volumes --remove-orphans >/dev/null 2>&1 || true
  [[ -z "$network_override" ]] || rm -f "$network_override"
}
trap cleanup EXIT

wait_for_wordpress_health() {
  local expected_description="$1"
  container_id="$("${compose[@]}" ps -q wordpress)"
  for _ in $(seq 1 90); do
    health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container_id")"
    [[ "$health" == healthy ]] && return 0
    [[ "$health" == unhealthy ]] && { "${compose[@]}" logs wordpress; return 1; }
    sleep 2
  done

  "${compose[@]}" logs
  printf '%s did not become healthy\n' "$expected_description" >&2
  return 1
}

wait_for_container_http() {
  local container_id="$1"
  local url="$2"
  local description="$3"
  local state

  for _ in $(seq 1 30); do
    state="$(docker inspect --format '{{.State.Status}}' "$container_id" 2>/dev/null || true)"
    if [[ "$state" == "running" ]] && docker exec "$container_id" curl -fsS "$url" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done

  docker logs "$container_id" 2>&1 || true
  printf '%s did not become reachable\n' "$description" >&2
  return 1
}

"${compose[@]}" build wordpress
"$script_dir/smoke-image.sh" "$base_test_image"
"$script_dir/site-data-layout.sh" "$base_test_image" "${ICOOL_LEGACY_IMAGE:-}"

port_probe_id="$(docker run -d \
  -e PORT=18081 \
  -e WORDPRESS_DB_HOST=127.0.0.1:3306 \
  -e WORDPRESS_DB_NAME=wordpress \
  -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=dynamic-port-probe \
  "$base_test_image")"
wait_for_container_http "$port_probe_id" http://127.0.0.1:18081/healthz 'Default configuration probe'
docker exec "$port_probe_id" curl -fsS http://127.0.0.1:18081/healthz >/dev/null
docker exec "$port_probe_id" curl -fsS http://127.0.0.1:18081/fpm-ping | grep -qx pong
docker exec "$port_probe_id" curl -fsS http://127.0.0.1:18081/php-healthz | grep -qx php-ok
docker exec "$port_probe_id" grep -qx 'pm = dynamic' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'pm.max_children = 12' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'pm.start_servers = 4' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'pm.min_spare_servers = 3' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'pm.max_spare_servers = 6' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'pm.max_requests = 500' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'request_terminate_timeout = 120s' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'request_slowlog_timeout = 3s' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$port_probe_id" grep -qx 'opcache.memory_consumption = 192' /usr/local/etc/php/conf.d/zzz-icool-opcache-runtime.ini
docker exec "$port_probe_id" grep -qx 'opcache.interned_strings_buffer = 16' /usr/local/etc/php/conf.d/zzz-icool-opcache-runtime.ini
docker exec "$port_probe_id" grep -qx 'opcache.max_accelerated_files = 20000' /usr/local/etc/php/conf.d/zzz-icool-opcache-runtime.ini
docker exec "$port_probe_id" grep -q 'listen 18081 default_server;' /etc/nginx/conf.d/default.conf
docker rm -f "$port_probe_id" >/dev/null
port_probe_id=""

custom_config_probe_id="$(docker run -d \
  -e PORT=18083 \
  -e WORDPRESS_DB_HOST=127.0.0.1:3306 \
  -e WORDPRESS_DB_NAME=wordpress \
  -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=custom-config-probe \
  -e PHP_FPM_MAX_CHILDREN=18 \
  -e PHP_FPM_START_SERVERS=5 \
  -e PHP_FPM_MIN_SPARE_SERVERS=4 \
  -e PHP_FPM_MAX_SPARE_SERVERS=9 \
  -e PHP_FPM_MAX_REQUESTS=321 \
  -e PHP_FPM_REQUEST_TERMINATE_TIMEOUT=45s \
  -e PHP_FPM_SLOWLOG_TIMEOUT=0 \
  -e PHP_OPCACHE_MEMORY_CONSUMPTION=256 \
  -e PHP_OPCACHE_INTERNED_STRINGS_BUFFER=32 \
  -e PHP_OPCACHE_MAX_ACCELERATED_FILES=30000 \
  -e PHP_OPCACHE_ENABLE=0 \
  -e PHP_OPCACHE_VALIDATE_TIMESTAMPS=0 \
  -e PHP_OPCACHE_REVALIDATE_FREQ=0 \
  "$base_test_image")"
wait_for_container_http "$custom_config_probe_id" http://127.0.0.1:18083/php-healthz 'Custom configuration probe'
docker exec "$custom_config_probe_id" grep -qx 'pm.max_children = 18' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" grep -qx 'pm.start_servers = 5' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" grep -qx 'pm.min_spare_servers = 4' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" grep -qx 'pm.max_spare_servers = 9' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" grep -qx 'pm.max_requests = 321' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" grep -qx 'request_terminate_timeout = 45s' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" grep -qx 'request_slowlog_timeout = 0' /usr/local/etc/php-fpm.d/zz-icool.conf
docker exec "$custom_config_probe_id" php -r '
if (
    !extension_loaded("Zend OPcache")
    || ini_get("opcache.enable") !== "0"
    || ini_get("opcache.memory_consumption") !== "256"
    || ini_get("opcache.interned_strings_buffer") !== "32"
    || ini_get("opcache.max_accelerated_files") !== "30000"
    || ini_get("opcache.validate_timestamps") !== "0"
    || ini_get("opcache.revalidate_freq") !== "0"
) {
    exit(1);
}
'
docker rm -f "$custom_config_probe_id" >/dev/null
custom_config_probe_id=""

invalid_fpm_output="$(docker run --rm \
  -e WORDPRESS_DB_HOST=127.0.0.1:3306 \
  -e WORDPRESS_DB_NAME=wordpress \
  -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=invalid-fpm-probe \
  -e PHP_FPM_MAX_CHILDREN=12 \
  -e PHP_FPM_START_SERVERS=13 \
  "$base_test_image" 2>&1 || true)"
if ! grep -Fq 'PHP_FPM_START_SERVERS must not exceed PHP_FPM_MAX_CHILDREN' <<<"$invalid_fpm_output"; then
  printf 'Invalid PHP-FPM process limit was not rejected clearly\n%s\n' "$invalid_fpm_output" >&2
  exit 1
fi

invalid_opcache_output="$(docker run --rm \
  -e WORDPRESS_DB_HOST=127.0.0.1:3306 \
  -e WORDPRESS_DB_NAME=wordpress \
  -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=invalid-opcache-probe \
  -e PHP_OPCACHE_MEMORY_CONSUMPTION=0 \
  "$base_test_image" 2>&1 || true)"
if ! grep -Fq 'PHP_OPCACHE_MEMORY_CONSUMPTION must be a positive integer' <<<"$invalid_opcache_output"; then
  printf 'Invalid OPcache setting was not rejected clearly\n%s\n' "$invalid_opcache_output" >&2
  exit 1
fi

export ICOOL_WORDPRESS_IMAGE="$base_test_image"
"${compose[@]}" up -d

wait_for_wordpress_health 'WordPress container'

"${compose[@]}" exec -T wordpress wp core install \
  --allow-root \
  --url="http://localhost:${WORDPRESS_PORT}" \
  --title="iCool integration" \
  --admin_user="integration-admin" \
  --admin_password="integration-password-only" \
  --admin_email="integration@example.invalid" \
  --skip-email

homepage_status="$(curl -sS -o /dev/null -w '%{http_code}' "http://localhost:${WORDPRESS_PORT}/")"
if [[ "$homepage_status" != "200" ]]; then
  printf 'Expected homepage HTTP 200 without redirect, got %s\n' "$homepage_status" >&2
  exit 1
fi
# Verify normalized host + port, including a hostile absolute-form mismatch.
authority_probe="/opt/icool/wordpress/icool-authority-probe.php"
"${compose[@]}" exec -T wordpress sh -ec 'cat > /opt/icool/wordpress/icool-authority-probe.php' <<'PHP'
<?php echo $_SERVER["HTTP_HOST"];
PHP
[[ "$(curl -fsS "http://localhost:${WORDPRESS_PORT}/icool-authority-probe.php")" == "localhost:${WORDPRESS_PORT}" ]]
[[ "$(curl -fsS -H 'Host: attacker.invalid:54321' --request-target 'http://effective.example.invalid/icool-authority-probe.php' "http://127.0.0.1:${WORDPRESS_PORT}/")" == 'effective.example.invalid' ]]
[[ "$(curl -fsS -H 'Host: effective.example.invalid:54321' --request-target 'http://effective.example.invalid/icool-authority-probe.php' "http://127.0.0.1:${WORDPRESS_PORT}/")" == 'effective.example.invalid' ]]
"${compose[@]}" exec -T wordpress rm -f "$authority_probe"
curl -fsS "http://127.0.0.1:${WORDPRESS_PORT}/readyz" | grep -qx ready
"${compose[@]}" exec -T wordpress curl -fsS http://127.0.0.1:8080/fpm-ping | grep -qx pong
"${compose[@]}" exec -T wordpress curl -fsS http://127.0.0.1:8080/php-healthz | grep -qx php-ok
"${compose[@]}" exec -T wordpress curl -fsS http://127.0.0.1:8080/fpm-status | grep -Fq 'pool:                 www'
for endpoint in fpm-ping fpm-status php-healthz; do
  external_status="$(docker run --rm \
    --network "${COMPOSE_PROJECT_NAME}_default" \
    --entrypoint curl \
    "$base_test_image" \
    -sS -o /dev/null -w '%{http_code}' "http://wordpress:8080/${endpoint}")"
  if [[ "$external_status" != "403" ]]; then
    printf 'Expected external /%s to return 403, got %s\n' "$endpoint" "$external_status" >&2
    exit 1
  fi
done
# Directory-slash redirects must stay relative so a TLS proxy never receives
# the container's own scheme and port (e.g. http://host:8080/wp-admin/).
for directory in wp-admin wp-content; do
  slash_headers="$(curl -sS -D - -o /dev/null "http://127.0.0.1:${WORDPRESS_PORT}/${directory}" | tr -d '\r')"
  if ! grep -qx 'HTTP/1.1 301 Moved Permanently' <<<"$slash_headers" \
    || ! grep -qix "location: /${directory}/" <<<"$slash_headers"; then
    printf 'Expected relative 301 Location: /%s/, got:\n%s\n' "$directory" "$slash_headers" >&2
    exit 1
  fi
done
admin_status="$(curl -sS -o /dev/null -w '%{http_code}' "http://localhost:${WORDPRESS_PORT}/wp-admin/")"
if [[ "$admin_status" != "302" && "$admin_status" != "303" ]]; then
  printf 'Expected wp-admin to require authentication, got %s\n' "$admin_status" >&2
  exit 1
fi
rest_status="$(curl -sS -o /dev/null -w '%{http_code}' "http://localhost:${WORDPRESS_PORT}/?rest_route=/")"
if [[ "$rest_status" != "200" ]]; then
  printf 'Expected WordPress REST API to return 200, got %s\n' "$rest_status" >&2
  exit 1
fi
"${compose[@]}" exec -T wordpress grep -Eq '^pm\.max_children = [1-9][0-9]*$' /usr/local/etc/php-fpm.d/zz-icool.conf
"${compose[@]}" exec -T wordpress grep -qx 'pm.max_children = 12' /usr/local/etc/php-fpm.d/zz-icool.conf
"${compose[@]}" exec -T wordpress grep -qx 'opcache.memory_consumption = 192' /usr/local/etc/php/conf.d/zzz-icool-opcache-runtime.ini
"${compose[@]}" exec -T wordpress php -r '
if (
    !extension_loaded("Zend OPcache")
    || ini_get("opcache.enable") !== "1"
    || ini_get("opcache.memory_consumption") !== "192"
    || ini_get("opcache.interned_strings_buffer") !== "16"
    || ini_get("opcache.max_accelerated_files") !== "20000"
    || ini_get("opcache.validate_timestamps") !== "1"
    || ini_get("opcache.revalidate_freq") !== "2"
) {
    exit(1);
}
'
"${compose[@]}" exec -T wordpress grep -Eq '^[[:space:]]*listen 8080 default_server;' /etc/nginx/conf.d/default.conf
"${compose[@]}" exec -T wordpress wp core version --allow-root | grep -qx "$WORDPRESS_VERSION"
"${compose[@]}" exec -T wordpress wp core verify-checksums --allow-root
"${compose[@]}" exec -T --user www-data -e WP_CLI_CACHE_DIR=/tmp/wp-cli-cache wordpress wp core update \
  --version="$WORDPRESS_VERSION" \
  --force
"${compose[@]}" exec -T wordpress wp core verify-checksums --allow-root
"${compose[@]}" exec -T wordpress php -r "exit(str_starts_with(PHP_VERSION, '${php_line}.') ? 0 : 1);"
"${compose[@]}" exec -T --user www-data wordpress test -w /opt/icool/wordpress/wp-includes/version.php
"${compose[@]}" exec -T --user www-data wordpress test -w /opt/icool/wordpress/wp-admin
"${compose[@]}" exec -T --user www-data wordpress test ! -w /opt/icool/wordpress/wp-config.php
"${compose[@]}" exec -T wordpress sh -ec \
  'test "$(stat -c "%U:%G:%a" /opt/icool/wordpress/wp-config.php)" = root:root:644'
"${compose[@]}" exec -T --user www-data wordpress wp eval '
if (
    !defined("FS_METHOD")
    || FS_METHOD !== "direct"
    || get_filesystem_method() !== "direct"
    || !defined("WP_AUTO_UPDATE_CORE")
    || WP_AUTO_UPDATE_CORE !== "minor"
) {
    fwrite(STDERR, "WordPress direct filesystem method is not active\n");
    exit(1);
}
global $wp_filesystem;
if (!WP_Filesystem()) {
    fwrite(STDERR, "WordPress filesystem initialization failed\n");
    exit(1);
}
$probe = WP_PLUGIN_DIR . "/icool-filesystem-regression.php";
if (!$wp_filesystem->put_contents($probe, "<?php\n/* iCool filesystem regression probe */\n", FS_CHMOD_FILE)) {
    fwrite(STDERR, "WordPress filesystem write failed\n");
    exit(1);
}
if (!$wp_filesystem->delete($probe) || file_exists($probe)) {
    fwrite(STDERR, "WordPress filesystem delete failed\n");
    exit(1);
}
$coreProbe = ABSPATH . "wp-admin/includes/icool-core-regression.php";
if (!$wp_filesystem->put_contents($coreProbe, "<?php\n/* iCool Core updater regression probe */\n", FS_CHMOD_FILE)) {
    fwrite(STDERR, "WordPress Core write failed\n");
    exit(1);
}
if (!$wp_filesystem->delete($coreProbe) || file_exists($coreProbe)) {
    fwrite(STDERR, "WordPress Core delete failed\n");
    exit(1);
}
'

max_allowed_packet="$("${compose[@]}" exec -T mariadb sh -ec \
  'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" --batch --skip-column-names -e "SELECT @@GLOBAL.max_allowed_packet" 2>/dev/null')"
if [[ "$max_allowed_packet" != "268435456" ]]; then
  printf 'Expected MariaDB max_allowed_packet=268435456, got %s\n' "$max_allowed_packet" >&2
  exit 1
fi
database_defaults="$("${compose[@]}" exec -T mariadb sh -ec 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" --batch --skip-column-names -e "SELECT @@GLOBAL.character_set_server, @@GLOBAL.collation_server" 2>/dev/null')"
[[ "$database_defaults" == $'utf8mb4\tutf8mb4_unicode_520_ci' ]]

"${compose[@]}" exec -T wordpress php -r '
$redis = new Redis();
$redis->connect((string) getenv("WORDPRESS_REDIS_HOST"), (int) getenv("WORDPRESS_REDIS_PORT"), 2);
$redis->auth((string) getenv("WORDPRESS_REDIS_PASSWORD"));
if ($redis->ping() !== true) {
    fwrite(STDERR, "Redis ping failed\n");
    exit(1);
}
'

concurrency_probe="/opt/icool/wordpress/icool-concurrency-probe.php"
concurrency_results="$(mktemp -d)"
"${compose[@]}" exec -T wordpress sh -ec \
  "printf '%s\\n' '<?php sleep(2); echo \"worker-ok\", PHP_EOL;' > '$concurrency_probe'"
concurrency_started="$(date +%s)"
seq 1 12 | xargs -P12 -I{} curl -fsS --max-time 8 \
  -o "$concurrency_results/{}.out" \
  "http://127.0.0.1:${WORDPRESS_PORT}/icool-concurrency-probe.php?request={}"
[[ "$(find "$concurrency_results" -type f -name '*.out' | wc -l | tr -d ' ')" == "12" ]]
grep -lx worker-ok "$concurrency_results"/*.out | wc -l | tr -d ' ' | grep -qx 12
concurrency_elapsed=$(( $(date +%s) - concurrency_started ))
if (( concurrency_elapsed > 5 )); then
  printf 'Expected 12 PHP workers to complete 12 two-second requests in at most 5 seconds, got %ss\n' "$concurrency_elapsed" >&2
  exit 1
fi
rm -rf "$concurrency_results"
concurrency_results=""
"${compose[@]}" exec -T wordpress rm -f "$concurrency_probe"

nginx_log_marker="icool-nginx-log-${php_line//./}-$$"
php_log_marker="icool-php-log-${php_line//./}-$$"
php_log_probe="/opt/icool/wordpress/icool-log-probe.php"
"${compose[@]}" exec -T wordpress sh -ec \
  "printf '%s\n' '<?php error_log((string) (\$_GET[\"marker\"] ?? \"missing\")); echo \"ok\";' > '$php_log_probe'"
curl -fsS "http://127.0.0.1:${WORDPRESS_PORT}/?probe=${nginx_log_marker}" >/dev/null
curl -fsS "http://127.0.0.1:${WORDPRESS_PORT}/icool-log-probe.php?marker=${php_log_marker}" | grep -qx ok
for _ in $(seq 1 20); do
  if "${compose[@]}" exec -T wordpress grep -Fq "$nginx_log_marker" /var/log/icool/nginx/access.log &&
     "${compose[@]}" exec -T wordpress grep -Fq "$php_log_marker" /var/log/icool/php/error.log; then
    break
  fi
  sleep 1
done
"${compose[@]}" exec -T wordpress grep -Fq "$nginx_log_marker" /var/log/icool/nginx/access.log
"${compose[@]}" exec -T wordpress grep -Fq "$php_log_marker" /var/log/icool/php/error.log
for _ in $(seq 1 20); do
  runtime_logs="$("${compose[@]}" logs wordpress)"
  if grep -Fq "$nginx_log_marker" <<<"$runtime_logs" && grep -Fq "$php_log_marker" <<<"$runtime_logs"; then
    break
  fi
  sleep 1
done
grep -Fq "$nginx_log_marker" <<<"$runtime_logs"
grep -Fq "$php_log_marker" <<<"$runtime_logs"
"${compose[@]}" exec -T wordpress grep -qx '    rotate 35' /etc/logrotate.d/icool-wordpress
"${compose[@]}" exec -T wordpress grep -qx '    maxage 35' /etc/logrotate.d/icool-wordpress

sleep 1
"${compose[@]}" exec -T wordpress logrotate --force \
  --state /var/log/icool/.logrotate.status \
  /etc/logrotate.d/icool-wordpress
postrotate_marker="icool-postrotate-${php_line//./}-$$"
postrotate_php_marker="icool-php-postrotate-${php_line//./}-$$"
curl -fsS "http://127.0.0.1:${WORDPRESS_PORT}/?probe=${postrotate_marker}" >/dev/null
curl -fsS "http://127.0.0.1:${WORDPRESS_PORT}/icool-log-probe.php?marker=${postrotate_php_marker}" | grep -qx ok
for _ in $(seq 1 20); do
  if "${compose[@]}" exec -T wordpress grep -Fq "$postrotate_marker" /var/log/icool/nginx/access.log &&
     "${compose[@]}" exec -T wordpress grep -Fq "$postrotate_php_marker" /var/log/icool/php/error.log; then
    break
  fi
  sleep 1
done
"${compose[@]}" exec -T wordpress grep -Fq "$postrotate_marker" /var/log/icool/nginx/access.log
"${compose[@]}" exec -T wordpress grep -Fq "$postrotate_php_marker" /var/log/icool/php/error.log
"${compose[@]}" exec -T wordpress sh -ec \
  "grep -Fq '$nginx_log_marker' /var/log/icool/nginx/access.log-*"
"${compose[@]}" exec -T wordpress sh -ec \
  "grep -Fq '$php_log_marker' /var/log/icool/php/error.log-*"
"${compose[@]}" exec -T wordpress rm -f "$php_log_probe"

"${compose[@]}" exec -T wordpress sh -ec 'printf "<?php echo 1;" > /var/www/site-data/wp-content/uploads/icool-blocked.php'
upload_status="$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:${WORDPRESS_PORT}/wp-content/uploads/icool-blocked.php")"
if [[ "$upload_status" != "403" ]]; then
  printf 'Expected uploads PHP probe to return 403, got %s\n' "$upload_status" >&2
  exit 1
fi

# The private storage directory sits outside the web root and must never be served.
"${compose[@]}" exec -T wordpress sh -ec \
  'install -m 0644 -o www-data -g www-data /dev/null /var/www/site-data/wpmh-private/icool-web-probe.txt
   echo private-storage-probe > /var/www/site-data/wpmh-private/icool-web-probe.txt'
for private_path in /wpmh-private/icool-web-probe.txt /wp-content/../wpmh-private/icool-web-probe.txt \
  /wp-content/%2e%2e/wpmh-private/icool-web-probe.txt /site-data/wpmh-private/icool-web-probe.txt; do
  # A transport failure aborts the script here instead of counting as "not served".
  private_response="$(curl -sS --path-as-is -w '\nstatus=%{http_code}\n' "http://127.0.0.1:${WORDPRESS_PORT}${private_path}")"
  if grep -Fq private-storage-probe <<<"$private_response" || ! grep -Eq '^status=[1-5][0-9][0-9]$' <<<"$private_response"; then
    printf 'Private storage is reachable over HTTP at %s\n' "$private_path" >&2
    exit 1
  fi
done
"${compose[@]}" exec -T wordpress rm -f /var/www/site-data/wpmh-private/icool-web-probe.txt

# Maintenance-agent endpoints must reach PHP: WordPress, not nginx, answers them.
# Without the agent installed WordPress answers "no route"; with plain
# permalinks the pretty URL is a WordPress 404 that still carries the REST
# discovery header. Either one proves the POST was handed to WordPress.
agent_route_response="$(curl -sS -i -X POST -H 'Content-Type: application/json' -H 'X-WPMH-Probe: 1' -d '{}' \
  "http://localhost:${WORDPRESS_PORT}/?rest_route=/wpmh/v1/action")"
grep -Fq rest_no_route <<<"$agent_route_response" || {
  printf '%s\n' "$agent_route_response" | head -n 20 >&2
  printf 'POST to the agent REST route did not reach WordPress\n' >&2
  exit 1
}
agent_pretty_response="$(curl -sS -i -X POST -H 'Content-Type: application/json' -H 'X-WPMH-Probe: 1' -d '{}' \
  "http://localhost:${WORDPRESS_PORT}/wp-json/wpmh/v1/action")"
grep -Eq 'rest_no_route|api\.w\.org' <<<"$agent_pretty_response" || {
  printf '%s\n' "$agent_pretty_response" | head -n 20 >&2
  printf 'POST to the agent REST URL did not reach WordPress\n' >&2
  exit 1
}
# The rescue entry point is a POST to the front page; the REST discovery header
# is produced by WordPress, so its presence shows PHP handled the request.
rescue_response="$(curl -sS -i -X POST "http://localhost:${WORDPRESS_PORT}/?wpmh_rescue=1")"
grep -Eq 'api\.w\.org' <<<"$rescue_response" || {
  printf '%s\n' "$rescue_response" | head -n 20 >&2
  printf 'POST to the rescue entry point did not reach WordPress\n' >&2
  exit 1
}
"${compose[@]}" exec -T wordpress wp eval --allow-root \
  'exit(ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC === 120 ? 0 : 1);'

core_config_checksum="$("${compose[@]}" exec -T wordpress sha256sum /usr/local/share/icool/wp-config.php | awk '{print $1}')"
"${compose[@]}" exec -T --user www-data wordpress sh -ec \
  'echo core-persistent > /opt/icool/wordpress/icool-core-persistence-check.txt'
"${compose[@]}" exec -T wordpress sh -ec \
  'echo content-persistent > /var/www/site-data/wp-content/uploads/icool-persistence-check.txt'
"${compose[@]}" up -d --force-recreate wordpress
wait_for_wordpress_health 'Recreated WordPress container'
"${compose[@]}" exec -T wordpress grep -qx core-persistent /opt/icool/wordpress/icool-core-persistence-check.txt
"${compose[@]}" exec -T wordpress grep -qx content-persistent /var/www/site-data/wp-content/uploads/icool-persistence-check.txt
recreated_config_checksum="$("${compose[@]}" exec -T wordpress sha256sum /opt/icool/wordpress/wp-config.php | awk '{print $1}')"
test "$recreated_config_checksum" = "$core_config_checksum"
"${compose[@]}" exec -T wordpress sh -ec \
  'test "$(stat -c "%U:%G:%a" /opt/icool/wordpress/wp-config.php)" = root:root:644'
"${compose[@]}" exec -T --user www-data wordpress test -w /opt/icool/wordpress/wp-admin
"${compose[@]}" exec -T wordpress sh -ec \
  "grep -Fq '$nginx_log_marker' /var/log/icool/nginx/access.log-*"

export ICOOL_WP_CONFIG_WRITABLE=1
"${compose[@]}" up -d --force-recreate wordpress
wait_for_wordpress_health 'Writable-config WordPress container'
"${compose[@]}" exec -T wordpress sh -ec \
  'test "$(stat -c "%U:%G:%a" /opt/icool/wordpress/wp-config.php)" = www-data:www-data:640'
"${compose[@]}" exec -T --user www-data wordpress test -w /opt/icool/wordpress/wp-config.php
"${compose[@]}" exec -T --user www-data wordpress sh -ec \
  'printf "\n/* icool-writable-config-persistence */\n" >> /opt/icool/wordpress/wp-config.php'
"${compose[@]}" up -d --force-recreate wordpress
wait_for_wordpress_health 'Recreated writable-config WordPress container'
"${compose[@]}" exec -T wordpress grep -Fq \
  'icool-writable-config-persistence' /opt/icool/wordpress/wp-config.php

export ICOOL_WP_CONFIG_WRITABLE=0
"${compose[@]}" up -d --force-recreate wordpress
wait_for_wordpress_health 'Relocked-config WordPress container'
"${compose[@]}" exec -T wordpress sh -ec \
  'test "$(stat -c "%U:%G:%a" /opt/icool/wordpress/wp-config.php)" = root:root:644'
"${compose[@]}" exec -T --user www-data wordpress test ! -w /opt/icool/wordpress/wp-config.php
if "${compose[@]}" exec -T wordpress grep -Fq \
  'icool-writable-config-persistence' /opt/icool/wordpress/wp-config.php; then
  printf 'Relocking wp-config.php did not restore the platform-managed configuration\n' >&2
  exit 1
fi

printf 'Integration checks passed for PHP %s\n' "$php_line"

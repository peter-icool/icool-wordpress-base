#!/usr/bin/env bash
set -Eeuo pipefail

readonly SITE_DATA_DIR="/var/www/site-data"
readonly CONTENT_DIR="${SITE_DATA_DIR}/wp-content"
readonly PRIVATE_DIR="${SITE_DATA_DIR}/wpmh-private"
# Content mount point used by Base Image 0.4.x and earlier. Kept only to
# recognise and migrate the Core symlink of an upgraded site.
readonly LEGACY_CONTENT_DIR="/var/www/wp-content"
readonly RUNTIME_DIR="/run/icool"
readonly FPM_RUNTIME_FILE="${RUNTIME_DIR}/fpm-runtime.json"
readonly SEED_DIR="/usr/local/share/icool-wp-content-seed"
readonly CORE_DIR="/opt/icool/wordpress"
readonly CORE_SEED_DIR="/usr/local/share/icool-wordpress-core-seed"
readonly CORE_MARKER="${CORE_DIR}/.icool-core-volume-v1"
readonly MANAGED_WP_CONFIG="/usr/local/share/icool/wp-config.php"
readonly ACTIVE_WP_CONFIG="${CORE_DIR}/wp-config.php"
readonly FPM_TEMPLATE="/usr/local/etc/php-fpm.d/zz-icool.conf.template"
readonly FPM_CONFIG="/usr/local/etc/php-fpm.d/zz-icool.conf"
readonly OPCACHE_TEMPLATE="/usr/local/share/icool/opcache-runtime.ini.template"
readonly OPCACHE_CONFIG="/usr/local/etc/php/conf.d/zzz-icool-opcache-runtime.ini"
readonly NGINX_TEMPLATE="/etc/nginx/templates/wordpress.conf.template"
readonly NGINX_CONFIG="/etc/nginx/conf.d/default.conf"
readonly LOG_DIR="/var/log/icool"
readonly NGINX_ACCESS_LOG="${LOG_DIR}/nginx/access.log"
readonly NGINX_ERROR_LOG="${LOG_DIR}/nginx/error.log"
readonly PHP_ACCESS_LOG="${LOG_DIR}/php/access.log"
readonly PHP_ERROR_LOG="${LOG_DIR}/php/error.log"
readonly PHP_SLOW_LOG="${LOG_DIR}/php/slow.log"
readonly LOGROTATE_TEMPLATE="/etc/logrotate.d/icool-wordpress.template"
readonly LOGROTATE_CONFIG="/etc/logrotate.d/icool-wordpress"
readonly LOGROTATE_STATE="${LOG_DIR}/.logrotate.status"

log() {
  printf '[icool-startup] %s\n' "$*"
}

require_environment() {
  local name
  for name in WORDPRESS_DB_HOST WORDPRESS_DB_NAME WORDPRESS_DB_USER WORDPRESS_DB_PASSWORD; do
    local file_name="${name}_FILE"
    if [[ -z "${!name:-}" && -z "${!file_name:-}" ]]; then
      printf '[icool-startup] ERROR: required environment variable %s is empty\n' "$name" >&2
      exit 64
    fi
    if [[ -n "${!file_name:-}" && ! -r "${!file_name}" ]]; then
      printf '[icool-startup] ERROR: %s points to an unreadable file\n' "$file_name" >&2
      exit 64
    fi
  done
}

require_positive_value() {
  local name="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[1-9][0-9]*$ ]]; then
    printf '[icool-startup] ERROR: %s must be a positive integer\n' "$name" >&2
    exit 64
  fi
}

require_nonnegative_value() {
  local name="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    printf '[icool-startup] ERROR: %s must be a non-negative integer\n' "$name" >&2
    exit 64
  fi
}

require_duration_value() {
  local name="$1"
  local value="$2"
  if [[ "$value" != "0" && ! "$value" =~ ^[1-9][0-9]*([smhd])?$ ]]; then
    printf '[icool-startup] ERROR: %s must be 0 or a positive duration such as 120s\n' "$name" >&2
    exit 64
  fi
}

# PHP-FPM reads a bare number as seconds; the suffixes are s, m, h and d.
duration_to_seconds() {
  local name="$1"
  local value="$2"
  local number="${value%[smhd]}"
  local unit="${value#"$number"}"
  if (( ${#number} > 9 )); then
    printf '[icool-startup] ERROR: %s is too large\n' "$name" >&2
    exit 64
  fi
  local seconds
  case "$unit" in
    m) seconds="$(( number * 60 ))" ;;
    h) seconds="$(( number * 3600 ))" ;;
    d) seconds="$(( number * 86400 ))" ;;
    *) seconds="$number" ;;
  esac
  # PHP-FPM keeps the limit as a signed 32-bit number of seconds; a larger
  # value wraps around there while this script would publish the unwrapped one.
  if (( seconds > 2147483647 )); then
    printf '[icool-startup] ERROR: %s is too large\n' "$name" >&2
    exit 64
  fi
  printf '%s\n' "$seconds"
}

# Publishes the effective PHP-FPM limits for PHP code. The default is applied
# inside this script and durations accept unit suffixes, so getenv() alone
# cannot tell a site what limit is really in force.
write_fpm_runtime_file() {
  local terminate_timeout_seconds="$1"
  local temporary_file
  install -d -m 0755 -o root -g root "$RUNTIME_DIR"
  temporary_file="$(mktemp "${RUNTIME_DIR}/.fpm-runtime.XXXXXX")"
  printf '{"request_terminate_timeout_sec":%s}\n' "$terminate_timeout_seconds" > "$temporary_file"
  chown root:root "$temporary_file"
  chmod 0644 "$temporary_file"
  mv -f "$temporary_file" "$FPM_RUNTIME_FILE"
}

resolve_runtime_value() {
  local public_name="$1"
  local legacy_name="$2"
  local fallback="$3"

  if [[ -n "${!public_name+x}" ]]; then
    printf '%s\n' "${!public_name}"
  elif [[ -n "$legacy_name" && -n "${!legacy_name+x}" && "${!legacy_name}" != "auto" ]]; then
    printf '%s\n' "${!legacy_name}"
  else
    printf '%s\n' "$fallback"
  fi
}

resolve_boolean_flag() {
  local name="$1"
  local value="${2,,}"
  case "$value" in
    1|true|yes|on) printf '1\n' ;;
    0|false|no|off) printf '0\n' ;;
    *)
      printf '[icool-startup] ERROR: %s must be true or false\n' "$name" >&2
      exit 64
      ;;
  esac
}

prepare_logs() {
  local retention_days="${ICOOL_LOG_RETENTION_DAYS}"
  local interval_seconds="${ICOOL_LOGROTATE_INTERVAL_SECONDS}"
  require_positive_value ICOOL_LOG_RETENTION_DAYS "$retention_days"
  require_positive_value ICOOL_LOGROTATE_INTERVAL_SECONDS "$interval_seconds"

  if (( retention_days < 30 )); then
    printf '[icool-startup] ERROR: ICOOL_LOG_RETENTION_DAYS must be at least 30\n' >&2
    exit 64
  fi

  install -d -m 0750 -o www-data -g www-data \
    "$LOG_DIR" "${LOG_DIR}/nginx" "${LOG_DIR}/php"
  install -d -m 0755 /run/php
  touch "$NGINX_ACCESS_LOG" "$NGINX_ERROR_LOG" "$PHP_ACCESS_LOG" "$PHP_ERROR_LOG" "$PHP_SLOW_LOG"
  chown www-data:www-data "$NGINX_ACCESS_LOG" "$NGINX_ERROR_LOG" "$PHP_ACCESS_LOG" "$PHP_ERROR_LOG" "$PHP_SLOW_LOG"
  chmod 0640 "$NGINX_ACCESS_LOG" "$NGINX_ERROR_LOG" "$PHP_ACCESS_LOG" "$PHP_ERROR_LOG" "$PHP_SLOW_LOG"

  sed "s/__RETENTION_DAYS__/${retention_days}/g" "$LOGROTATE_TEMPLATE" > "$LOGROTATE_CONFIG"
  logrotate --state "$LOGROTATE_STATE" "$LOGROTATE_CONFIG"
  log "persistent logs enabled at ${LOG_DIR}; retention=${retention_days} days"
}

log_maintenance_loop() {
  while true; do
    sleep "${ICOOL_LOGROTATE_INTERVAL_SECONDS}"
    logrotate --state "$LOGROTATE_STATE" "$LOGROTATE_CONFIG"
  done
}

render_nginx_config() {
  local port="${PORT:-8080}"
  require_positive_value PORT "$port"
  if (( port > 65535 )); then
    printf '[icool-startup] ERROR: PORT must be between 1 and 65535\n' >&2
    exit 64
  fi

  sed "s/__PORT__/${port}/g" "$NGINX_TEMPLATE" > "$NGINX_CONFIG"
  log "nginx listening on port ${port}"
}

render_fpm_config() {
  local pm max_children start_servers min_spare_servers max_spare_servers max_requests
  local terminate_timeout slowlog_timeout terminate_timeout_seconds
  pm="$(resolve_runtime_value PHP_FPM_PM '' dynamic)"
  max_children="$(resolve_runtime_value PHP_FPM_MAX_CHILDREN ICOOL_FPM_MAX_CHILDREN 12)"
  start_servers="$(resolve_runtime_value PHP_FPM_START_SERVERS ICOOL_FPM_START_SERVERS 4)"
  min_spare_servers="$(resolve_runtime_value PHP_FPM_MIN_SPARE_SERVERS ICOOL_FPM_MIN_SPARE_SERVERS 3)"
  max_spare_servers="$(resolve_runtime_value PHP_FPM_MAX_SPARE_SERVERS ICOOL_FPM_MAX_SPARE_SERVERS 6)"
  max_requests="$(resolve_runtime_value PHP_FPM_MAX_REQUESTS ICOOL_FPM_MAX_REQUESTS 500)"
  terminate_timeout="$(resolve_runtime_value PHP_FPM_REQUEST_TERMINATE_TIMEOUT '' 120s)"
  slowlog_timeout="$(resolve_runtime_value PHP_FPM_SLOWLOG_TIMEOUT '' 3s)"

  if [[ "$pm" != "dynamic" ]]; then
    printf '[icool-startup] ERROR: PHP_FPM_PM must be dynamic\n' >&2
    exit 64
  fi
  require_positive_value PHP_FPM_MAX_CHILDREN "$max_children"
  require_positive_value PHP_FPM_START_SERVERS "$start_servers"
  require_positive_value PHP_FPM_MIN_SPARE_SERVERS "$min_spare_servers"
  require_positive_value PHP_FPM_MAX_SPARE_SERVERS "$max_spare_servers"
  require_positive_value PHP_FPM_MAX_REQUESTS "$max_requests"
  require_duration_value PHP_FPM_REQUEST_TERMINATE_TIMEOUT "$terminate_timeout"
  require_duration_value PHP_FPM_SLOWLOG_TIMEOUT "$slowlog_timeout"
  terminate_timeout_seconds="$(duration_to_seconds PHP_FPM_REQUEST_TERMINATE_TIMEOUT "$terminate_timeout")"

  if (( start_servers > max_children )); then
    printf '[icool-startup] ERROR: PHP_FPM_START_SERVERS must not exceed PHP_FPM_MAX_CHILDREN\n' >&2
    exit 64
  fi
  if (( min_spare_servers > max_children )); then
    printf '[icool-startup] ERROR: PHP_FPM_MIN_SPARE_SERVERS must not exceed PHP_FPM_MAX_CHILDREN\n' >&2
    exit 64
  fi
  if (( max_spare_servers > max_children )); then
    printf '[icool-startup] ERROR: PHP_FPM_MAX_SPARE_SERVERS must not exceed PHP_FPM_MAX_CHILDREN\n' >&2
    exit 64
  fi
  if (( min_spare_servers > max_spare_servers )); then
    printf '[icool-startup] ERROR: PHP_FPM_MIN_SPARE_SERVERS must not exceed PHP_FPM_MAX_SPARE_SERVERS\n' >&2
    exit 64
  fi

  sed \
    -e "s/__PM__/${pm}/g" \
    -e "s/__MAX_CHILDREN__/${max_children}/g" \
    -e "s/__START_SERVERS__/${start_servers}/g" \
    -e "s/__MIN_SPARE_SERVERS__/${min_spare_servers}/g" \
    -e "s/__MAX_SPARE_SERVERS__/${max_spare_servers}/g" \
    -e "s/__MAX_REQUESTS__/${max_requests}/g" \
    -e "s/__REQUEST_TERMINATE_TIMEOUT__/${terminate_timeout}/g" \
    -e "s/__SLOWLOG_TIMEOUT__/${slowlog_timeout}/g" \
    -e "s|__SLOWLOG_PATH__|${PHP_SLOW_LOG}|g" \
    "$FPM_TEMPLATE" > "$FPM_CONFIG"
  write_fpm_runtime_file "$terminate_timeout_seconds"

  if [[ "$slowlog_timeout" == "0" ]]; then
    log "php-fpm pm=${pm} max_children=${max_children} start_servers=${start_servers} min_spare=${min_spare_servers} max_spare=${max_spare_servers} max_requests=${max_requests} terminate_timeout=${terminate_timeout} slowlog=disabled"
  else
    log "php-fpm pm=${pm} max_children=${max_children} start_servers=${start_servers} min_spare=${min_spare_servers} max_spare=${max_spare_servers} max_requests=${max_requests} terminate_timeout=${terminate_timeout} slowlog_timeout=${slowlog_timeout}"
  fi
}

render_opcache_config() {
  local enable memory interned files validate revalidate
  enable="$(resolve_boolean_flag PHP_OPCACHE_ENABLE "$(resolve_runtime_value PHP_OPCACHE_ENABLE '' 1)")"
  memory="$(resolve_runtime_value PHP_OPCACHE_MEMORY_CONSUMPTION '' 192)"
  interned="$(resolve_runtime_value PHP_OPCACHE_INTERNED_STRINGS_BUFFER '' 16)"
  files="$(resolve_runtime_value PHP_OPCACHE_MAX_ACCELERATED_FILES '' 20000)"
  validate="$(resolve_boolean_flag PHP_OPCACHE_VALIDATE_TIMESTAMPS "$(resolve_runtime_value PHP_OPCACHE_VALIDATE_TIMESTAMPS '' 1)")"
  revalidate="$(resolve_runtime_value PHP_OPCACHE_REVALIDATE_FREQ '' 2)"
  require_positive_value PHP_OPCACHE_MEMORY_CONSUMPTION "$memory"
  require_positive_value PHP_OPCACHE_INTERNED_STRINGS_BUFFER "$interned"
  require_positive_value PHP_OPCACHE_MAX_ACCELERATED_FILES "$files"
  require_nonnegative_value PHP_OPCACHE_REVALIDATE_FREQ "$revalidate"

  sed \
    -e "s/__OPCACHE_ENABLE__/${enable}/g" \
    -e "s/__OPCACHE_MEMORY_CONSUMPTION__/${memory}/g" \
    -e "s/__OPCACHE_INTERNED_STRINGS_BUFFER__/${interned}/g" \
    -e "s/__OPCACHE_MAX_ACCELERATED_FILES__/${files}/g" \
    -e "s/__OPCACHE_VALIDATE_TIMESTAMPS__/${validate}/g" \
    -e "s/__OPCACHE_REVALIDATE_FREQ__/${revalidate}/g" \
    "$OPCACHE_TEMPLATE" > "$OPCACHE_CONFIG"

  log "opcache enabled=${enable} memory=${memory}M interned_strings=${interned}M max_files=${files} validate_timestamps=${validate} revalidate_freq=${revalidate}"
}

# Checked before anything is written: a symlink here would redirect the
# content seed, or the web-visible wp-content path, into another directory.
require_site_data_directories() {
  local directory
  for directory in "$CONTENT_DIR" "$PRIVATE_DIR"; do
    if [[ -L "$directory" || ( -e "$directory" && ! -d "$directory" ) ]]; then
      printf '[icool-startup] ERROR: %s must be a directory\n' "$directory" >&2
      exit 65
    fi
  done
}

# A site upgraded from Base Image 0.4.x keeps its Core volume, whose
# wp-content symlink still points at the old mount point. If the content
# directory is empty at that moment the site data was not moved into the new
# volume, and seeding it would start the site with a blank wp-content.
guard_legacy_content_layout() {
  if [[ -L "$CORE_DIR/wp-content" &&
        "$(readlink "$CORE_DIR/wp-content")" == "$LEGACY_CONTENT_DIR" ]]; then
    if [[ ! -d "$CONTENT_DIR" ||
          -z "$(find "$CONTENT_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
      printf '[icool-startup] ERROR: the Core volume comes from a site that stored wp-content at %s, but %s is empty\n' \
        "$LEGACY_CONTENT_DIR" "$CONTENT_DIR" >&2
      printf '[icool-startup] ERROR: move the existing wp-content into the wp-content directory of the volume mounted at %s before starting this image\n' \
        "$SITE_DATA_DIR" >&2
      exit 65
    fi
  fi
}

# wp-content and the private storage directory must be siblings on one mount:
# moving a directory between them has to be a rename, never a copy.
# Reported once here; the platform configuration then leaves the constant
# undefined without logging on every request. The site still starts.
check_agent_secret_file() {
  local secret_file="${WPMH_AGENT_SECRET_FILE:-}"
  [[ -n "$secret_file" ]] || return 0
  # The same test the platform configuration applies, run as the PHP user, so
  # this report always matches whether the constant ends up defined.
  # shellcheck disable=SC2016
  if ! setpriv --reuid=www-data --regid=www-data --clear-groups php -r \
    '$f = $argv[1]; exit(is_file($f) && is_readable($f) && trim((string) file_get_contents($f)) !== "" ? 0 : 1);' \
    -- "$secret_file" >/dev/null 2>&1; then
    printf '[icool-startup] ERROR: WPMH_AGENT_SECRET_FILE is set but the file is missing, empty or not readable by www-data; WPMH_AGENT_SECRET will not be defined\n' >&2
  fi
}

prepare_private_storage() {
  local content_mount private_mount plugins_mount mount_targets
  mkdir -p "$PRIVATE_DIR"
  # Only the directory itself: files inside keep the 0600 mode their owner set.
  chown www-data:www-data "$PRIVATE_DIR"
  chmod 0700 "$PRIVATE_DIR"

  content_mount="$(findmnt -no TARGET -T "$CONTENT_DIR" || true)"
  private_mount="$(findmnt -no TARGET -T "$PRIVATE_DIR" || true)"
  plugins_mount="$(findmnt -no TARGET -T "$CONTENT_DIR/plugins" || true)"
  if [[ -z "$content_mount" || "$content_mount" != "$private_mount" || "$plugins_mount" != "$private_mount" ]]; then
    printf '[icool-startup] ERROR: %s and %s must be on the same mount; mount one volume at %s\n' \
      "$CONTENT_DIR" "$PRIVATE_DIR" "$SITE_DATA_DIR" >&2
    exit 65
  fi
  # Without a volume the directories sit on the container filesystem, where
  # they pass the comparison above and are lost when the container is replaced.
  if [[ "$content_mount" != "$SITE_DATA_DIR" ]]; then
    printf '[icool-startup] ERROR: no volume is mounted at %s; site data would not persist\n' "$SITE_DATA_DIR" >&2
    exit 65
  fi
  # A plugin directory mounted on its own could not be renamed into the
  # private storage directory either.
  # The list is read in full first; searching it inside a pipeline would let an
  # early match end the pipeline with a failure status and skip the refusal.
  if ! mount_targets="$(findmnt -rno TARGET)"; then
    printf '[icool-startup] ERROR: cannot list the mounted filesystems\n' >&2
    exit 65
  fi
  if grep -q "^${CONTENT_DIR}/plugins/" <<<"$mount_targets"; then
    printf '[icool-startup] ERROR: nothing may be mounted below %s; it must be on the same mount as %s\n' \
      "$CONTENT_DIR/plugins" "$PRIVATE_DIR" >&2
    exit 65
  fi
}

prepare_content() {
  mkdir -p "$CONTENT_DIR"

  if [[ -z "$(find "$CONTENT_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
    log 'initializing empty wp-content volume'
    cp -a "$SEED_DIR"/. "$CONTENT_DIR"/
  fi

  mkdir -p "$CONTENT_DIR/uploads" "$CONTENT_DIR/upgrade" "$CONTENT_DIR/languages" "$CONTENT_DIR/mu-plugins" "$CONTENT_DIR/plugins"

  if [[ ! -e "$CONTENT_DIR/.icool-permissions-v1" || "${ICOOL_FIX_CONTENT_PERMISSIONS}" == "1" ]]; then
    log 'applying wp-content ownership'
    chown -R www-data:www-data "$CONTENT_DIR"
    touch "$CONTENT_DIR/.icool-permissions-v1"
    chown www-data:www-data "$CONTENT_DIR/.icool-permissions-v1"
  fi

  repair_content_directory_ownership
}

# WordPress creates folders such as uploads/2026/12 while it runs. A process
# running as root, for example WP-CLI started with --allow-root, can leave such
# a folder owned by root, and every later upload into it fails. The full repair
# above runs only once, so on every start hand back the folders that commonly
# break: the top level of wp-content and the year and month folders of uploads.
# Only these levels are checked, so the cost does not grow with the number of
# uploaded files. Files and symlinks are left alone.
repair_content_directory_ownership() {
  local -a directories=()
  local directory
  while IFS= read -r -d '' directory; do
    directories+=("$directory")
  done < <(
    find "$CONTENT_DIR" -mindepth 1 -maxdepth 1 -type d \( ! -user www-data -o ! -group www-data \) -print0
    find "$CONTENT_DIR/uploads" -mindepth 1 -maxdepth 2 -type d \( ! -user www-data -o ! -group www-data \) -print0
  )
  ((${#directories[@]} > 0)) || return 0
  chown www-data:www-data -- "${directories[@]}"
  log "repaired ownership of ${#directories[@]} wp-content directories not owned by www-data"
}

prepare_core() {
  mkdir -p "$CORE_DIR"

  if [[ -z "$(find "$CORE_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
    log 'initializing empty WordPress Core volume from image seed'
    cp -a "$CORE_SEED_DIR"/. "$CORE_DIR"/
  elif [[ ! -f "$CORE_DIR/wp-includes/version.php" ]]; then
    printf '[icool-startup] ERROR: non-empty Core volume does not contain a valid WordPress installation\n' >&2
    exit 65
  fi

  if [[ -L "$CORE_DIR/wp-content" ]]; then
    local content_link_target
    content_link_target="$(readlink "$CORE_DIR/wp-content")"
    if [[ "$content_link_target" == "$LEGACY_CONTENT_DIR" ]]; then
      # guard_legacy_content_layout already proved the new directory holds data.
      ln -sfn "$CONTENT_DIR" "$CORE_DIR/.wp-content.icool-migrate"
      mv -fT "$CORE_DIR/.wp-content.icool-migrate" "$CORE_DIR/wp-content"
      chown -h www-data:www-data "$CORE_DIR/wp-content"
      log "migrated Core wp-content symlink from ${LEGACY_CONTENT_DIR} to ${CONTENT_DIR}"
    elif [[ "$content_link_target" != "$CONTENT_DIR" ]]; then
      printf '[icool-startup] ERROR: Core wp-content symlink has an unexpected target\n' >&2
      exit 65
    fi
  elif [[ -e "$CORE_DIR/wp-content" ]]; then
    printf '[icool-startup] ERROR: Core volume contains wp-content instead of the managed symlink\n' >&2
    exit 65
  else
    ln -s "$CONTENT_DIR" "$CORE_DIR/wp-content"
  fi

  if [[ ! -e "$CORE_MARKER" || "${ICOOL_FIX_CORE_PERMISSIONS}" == "1" ]]; then
    log 'applying WordPress Core ownership'
    chown -R www-data:www-data "$CORE_DIR"
    touch "$CORE_MARKER"
    chown www-data:www-data "$CORE_MARKER"
  fi

  if [[ -L "$ACTIVE_WP_CONFIG" ||
        ( -e "$ACTIVE_WP_CONFIG" && ! -f "$ACTIVE_WP_CONFIG" ) ]]; then
    printf '[icool-startup] ERROR: wp-config.php must be a regular file\n' >&2
    exit 65
  fi

  local config_writable
  config_writable="$(resolve_boolean_flag ICOOL_WP_CONFIG_WRITABLE "${ICOOL_WP_CONFIG_WRITABLE}")"
  if [[ "$config_writable" == "1" ]]; then
    if [[ ! -e "$ACTIVE_WP_CONFIG" ]]; then
      install -m 0640 -o www-data -g www-data "$MANAGED_WP_CONFIG" "$ACTIVE_WP_CONFIG"
    else
      chown www-data:www-data "$ACTIVE_WP_CONFIG"
      chmod 0640 "$ACTIVE_WP_CONFIG"
    fi
    log 'wp-config.php writable mode enabled; existing config preserved'
  else
    install -m 0644 -o root -g root "$MANAGED_WP_CONFIG" "$ACTIVE_WP_CONFIG"
    log 'wp-config.php locked to the platform-managed configuration'
  fi
}

run_entrypoint_hooks() {
  local hook
  shopt -s nullglob
  for hook in /docker-entrypoint.d/*.sh; do
    log "running ${hook}"
    "$hook"
  done
  shopt -u nullglob
}

stop_services() {
  trap - TERM INT
  [[ -n "${logrotate_pid:-}" ]] && kill -TERM "$logrotate_pid" 2>/dev/null || true
  [[ -n "${log_tail_pid:-}" ]] && kill -TERM "$log_tail_pid" 2>/dev/null || true
  [[ -n "${nginx_pid:-}" ]] && kill -TERM "$nginx_pid" 2>/dev/null || true
  [[ -n "${fpm_pid:-}" ]] && kill -TERM "$fpm_pid" 2>/dev/null || true
  wait "${logrotate_pid:-}" "${log_tail_pid:-}" "${nginx_pid:-}" "${fpm_pid:-}" 2>/dev/null || true
}

require_environment
prepare_logs
render_nginx_config
render_fpm_config
render_opcache_config
require_site_data_directories
guard_legacy_content_layout
prepare_content
prepare_private_storage
check_agent_secret_file
prepare_core
run_entrypoint_hooks

nginx -t
php-fpm -t

trap stop_services TERM INT
tail -n 0 --quiet --follow=name --retry "$PHP_ACCESS_LOG" "$PHP_ERROR_LOG" "$PHP_SLOW_LOG" >&2 &
log_tail_pid=$!
log_maintenance_loop &
logrotate_pid=$!
php-fpm -F &
fpm_pid=$!
nginx -g 'daemon off;' &
nginx_pid=$!

set +e
wait -n "$fpm_pid" "$nginx_pid" "$logrotate_pid" "$log_tail_pid"
status=$?
set -e

log "a service exited with status ${status}; stopping container"
stop_services
exit "$status"

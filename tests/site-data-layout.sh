#!/usr/bin/env bash
# Checks the /var/www/site-data volume layout, the private storage directory,
# the published PHP-FPM runtime limits, the optional maintenance-agent settings
# and the migration of a Core volume created by Base Image 0.4.x.
#
# Usage: site-data-layout.sh IMAGE [LEGACY_IMAGE]
# LEGACY_IMAGE (optional) is a real 0.4.x image; when given, a real upgrade and
# rollback between the two images is exercised as well.
set -Eeuo pipefail

image="${1:-}"
legacy_image="${2:-}"
if [[ -z "$image" ]]; then
  printf 'Usage: %s IMAGE [LEGACY_IMAGE]\n' "$0" >&2
  exit 64
fi

prefix="icool-layout-$$-${RANDOM}"
work_dir="$(mktemp -d)"

# Containers and volumes are created inside command substitutions, so they are
# found again by label and name prefix instead of being tracked in variables.
cleanup() {
  local leftovers
  leftovers="$(docker ps -aq --filter "label=icool.layout-test=${prefix}")"
  [[ -z "$leftovers" ]] || docker rm -f -v $leftovers >/dev/null 2>&1 || true
  leftovers="$(docker volume ls -q --filter "name=${prefix}-")"
  [[ -z "$leftovers" ]] || docker volume rm -f $leftovers >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

fail() {
  printf 'site-data layout: %s\n' "$*" >&2
  exit 1
}

new_volume() {
  local name="${prefix}-$1"
  docker volume create "$name" >/dev/null
  printf '%s\n' "$name"
}

db_env=(
  -e WORDPRESS_DB_HOST=127.0.0.1:3306
  -e WORDPRESS_DB_NAME=wordpress
  -e WORDPRESS_DB_USER=wordpress
  -e WORDPRESS_DB_PASSWORD=layout-probe
)

# start_site IMAGE [docker run options...]; prints the container id once the
# web server answers, or fails with the container log.
start_site() {
  local run_image="$1"
  shift
  local id state
  id="$(docker run -d --label "icool.layout-test=${prefix}" "${db_env[@]}" "$@" "$run_image")"
  for _ in $(seq 1 60); do
    state="$(docker inspect --format '{{.State.Status}}' "$id")"
    if [[ "$state" == running ]] && docker exec "$id" curl -fsS http://127.0.0.1:8080/healthz >/dev/null 2>&1; then
      printf '%s\n' "$id"
      return 0
    fi
    [[ "$state" == exited ]] && break
    sleep 1
  done
  docker logs "$id" >&2 || true
  fail "container did not become reachable ($*)"
}

# expect_refusal EXIT_CODE MESSAGE [docker run options...]
# The container must exit by itself; one that keeps running was not refused.
expect_refusal() {
  local expected_code="$1" expected_message="$2"
  shift 2
  local id state="" output code
  id="$(docker run -d --label "icool.layout-test=${prefix}" "${db_env[@]}" "$@" "$image")"
  for _ in $(seq 1 30); do
    state="$(docker inspect --format '{{.State.Status}}' "$id")"
    [[ "$state" == exited ]] && break
    sleep 1
  done
  output="$(docker logs "$id" 2>&1)"
  [[ "$state" == exited ]] || { printf '%s\n' "$output" >&2; fail "container started instead of refusing ($*)"; }
  code="$(docker inspect --format '{{.State.ExitCode}}' "$id")"
  [[ "$code" == "$expected_code" ]] || { printf '%s\n' "$output" >&2; fail "expected exit ${expected_code}, got ${code} ($*)"; }
  grep -Fq -- "$expected_message" <<<"$output" || { printf '%s\n' "$output" >&2; fail "missing message: ${expected_message}"; }
}

in_volumes() {
  local core="$1" data="$2"
  shift 2
  docker run --rm --entrypoint sh -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data" "$image" -ec "$*"
}

platform_php() {
  docker run --rm --entrypoint php "$@" "$image" -r '
require "/usr/local/share/icool/wp-config-platform.php";
foreach (["WPMH_PRIVATE_STORAGE_DIR", "WPMH_AGENT_SECRET", "WPMH_ALLOWED_HUB_IP", "ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC"] as $name) {
    echo $name, "=", defined($name) ? var_export(constant($name), true) : "undefined", "\n";
}' 2>/dev/null
}

# --- fresh site: layout, permissions, single mount, runtime file -------------
core="$(new_volume core)"
data="$(new_volume data)"
site="$(start_site "$image" -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data")"
docker exec "$site" sh -ec '
  test "$(readlink /opt/icool/wordpress/wp-content)" = /var/www/site-data/wp-content
  test -f /var/www/site-data/wp-content/index.php
  test "$(stat -c "%a %U:%G" /var/www/site-data/wpmh-private)" = "700 www-data:www-data"
  test "$(findmnt -no TARGET -T /var/www/site-data/wp-content/plugins)" = /var/www/site-data
  test "$(findmnt -no TARGET -T /var/www/site-data/wpmh-private)" = /var/www/site-data
  test "$(stat -c "%a %U:%G" /run/icool/fpm-runtime.json)" = "644 root:root"
  test "$(cat /run/icool/fpm-runtime.json)" = "{\"request_terminate_timeout_sec\":120}"
  php -r "require \"/usr/local/share/icool/wp-config-platform.php\"; exit(ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC === 120 ? 0 : 1);"
' || fail 'fresh site layout is wrong'

# The content permission repair must leave the private directory and its files alone.
docker exec "$site" sh -ec '
  install -m 0600 -o www-data -g www-data /dev/null /var/www/site-data/wpmh-private/storage-config.json
  chmod 0755 /var/www/site-data/wpmh-private
'
docker rm -f -v "$site" >/dev/null
site="$(start_site "$image" -e ICOOL_FIX_CONTENT_PERMISSIONS=1 -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data")"
docker exec "$site" sh -ec '
  test "$(stat -c "%a %U:%G" /var/www/site-data/wpmh-private)" = "700 www-data:www-data"
  test "$(stat -c "%a %U:%G" /var/www/site-data/wpmh-private/storage-config.json)" = "600 www-data:www-data"
' || fail 'permission repair changed the private storage directory'
docker rm -f -v "$site" >/dev/null

# --- folders a root process created later are handed back on every start ----
# For example WP-CLI run with --allow-root creating uploads/2026/11. Only the
# top level of wp-content and the year and month folders are repaired; deeper
# folders, files and anything outside wp-content are left alone.
in_volumes "$core" "$data" '
  c=/var/www/site-data/wp-content
  mkdir -p "$c/uploads/2026/11/deeper" "$c/root-top"
  touch "$c/uploads/2026/11/root-file.txt"
  chown root:root "$c/uploads/2026" "$c/uploads/2026/11" "$c/uploads/2026/11/deeper" "$c/uploads/2026/11/root-file.txt" "$c/root-top"
  chown www-data:root "$c/plugins"
'
site="$(start_site "$image" -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data")"
docker exec "$site" sh -ec '
  c=/var/www/site-data/wp-content
  for d in "$c/uploads/2026" "$c/uploads/2026/11" "$c/root-top" "$c/plugins"; do
    test "$(stat -c "%U:%G" "$d")" = www-data:www-data
  done
  test "$(stat -c "%U:%G" "$c/uploads/2026/11/deeper")" = root:root
  test "$(stat -c "%U:%G" "$c/uploads/2026/11/root-file.txt")" = root:root
  test "$(stat -c "%a %U:%G" /var/www/site-data/wpmh-private)" = "700 www-data:www-data"
' || fail 'startup did not repair root-owned wp-content folders as expected'
docker logs "$site" 2>&1 | grep -Fq 'repaired ownership of 4 wp-content directories not owned by www-data' ||
  fail 'startup did not log the repaired folders'
docker rm -f -v "$site" >/dev/null

# A start with nothing to repair stays quiet.
site="$(start_site "$image" -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data")"
if docker logs "$site" 2>&1 | grep -Fq 'repaired ownership'; then
  fail 'startup reported a repair when nothing needed one'
fi
docker rm -f -v "$site" >/dev/null

# --- PHP-FPM limit is published in whole seconds -----------------------------
for pair in 2m:120 1h:3600 45:45 0:0; do
  site="$(start_site "$image" -e "PHP_FPM_REQUEST_TERMINATE_TIMEOUT=${pair%%:*}")"
  docker exec "$site" sh -ec "
    test \"\$(cat /run/icool/fpm-runtime.json)\" = '{\"request_terminate_timeout_sec\":${pair##*:}}'
    php -r 'require \"/usr/local/share/icool/wp-config-platform.php\"; exit(ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC === ${pair##*:} ? 0 : 1);'
  " || fail "PHP_FPM_REQUEST_TERMINATE_TIMEOUT=${pair%%:*} was not published as ${pair##*:}"
  docker rm -f -v "$site" >/dev/null
done
expect_refusal 64 'PHP_FPM_REQUEST_TERMINATE_TIMEOUT is too large' -e PHP_FPM_REQUEST_TERMINATE_TIMEOUT=9999999999d
# PHP-FPM stores the limit as a signed 32-bit number of seconds: 24855 days fits, 24856 does not.
expect_refusal 64 'PHP_FPM_REQUEST_TERMINATE_TIMEOUT is too large' -e PHP_FPM_REQUEST_TERMINATE_TIMEOUT=24856d
expect_refusal 64 'PHP_FPM_REQUEST_TERMINATE_TIMEOUT is too large' -e PHP_FPM_REQUEST_TERMINATE_TIMEOUT=2147483648
site="$(start_site "$image" -e PHP_FPM_REQUEST_TERMINATE_TIMEOUT=24855d)"
docker exec "$site" sh -ec '
  test "$(cat /run/icool/fpm-runtime.json)" = "{\"request_terminate_timeout_sec\":2147472000}"
  php-fpm -tt 2>&1 | grep -Eq "request_terminate_timeout = 2147472000s?$"
' || fail 'the largest accepted duration is not what PHP-FPM applies'
docker rm -f -v "$site" >/dev/null

# --- wp-content and private storage on different mounts ----------------------
split_content="$(new_volume split-content)"
split_private="$(new_volume split-private)"
expect_refusal 65 'must be on the same mount' \
  -v "$split_content:/var/www/site-data/wp-content" -v "$split_private:/var/www/site-data/wpmh-private"

# A plugin directory on its own mount could not be renamed into private storage.
plugins_volume="$(new_volume plugins)"
expect_refusal 65 'must be on the same mount' \
  -v "$data:/var/www/site-data" -v "$plugins_volume:/var/www/site-data/wp-content/plugins"
expect_refusal 65 'nothing may be mounted below' \
  -v "$data:/var/www/site-data" -v "$plugins_volume:/var/www/site-data/wp-content/plugins/akismet"

# The mount list is read completely before it is searched: a match followed by
# a long list must still be refused (an early-exiting grep in a pipeline would
# turn the match into a failed pipeline and let the mount through).
cat > "$work_dir/findmnt" <<'FINDMNT'
#!/bin/sh
case "$*" in
  *-T*) echo /var/www/site-data ;;
  *)
    echo /var/www/site-data/wp-content/plugins/akismet
    i=0
    while [ "$i" -lt 20000 ]; do echo "/mnt/filler-$i"; i=$((i + 1)); done
    ;;
esac
FINDMNT
chmod 0755 "$work_dir/findmnt"
expect_refusal 65 'nothing may be mounted below' -v "$work_dir/findmnt:/usr/local/sbin/findmnt:ro"

# A platform that ignores the image's volume declaration and mounts nothing
# leaves every directory on the container filesystem: all three paths share a
# mount, yet nothing would persist. Docker always honours the declaration, so
# the lookup is replaced to reproduce it.
cat > "$work_dir/findmnt-rootfs" <<'FINDMNT'
#!/bin/sh
echo /
FINDMNT
chmod 0755 "$work_dir/findmnt-rootfs"
expect_refusal 65 'no volume is mounted at /var/www/site-data' -v "$work_dir/findmnt-rootfs:/usr/local/sbin/findmnt:ro"

# --- wp-content as a symlink into private storage ----------------------------
linked_core="$(new_volume linked-core)"
linked_data="$(new_volume linked-data)"
in_volumes "$linked_core" "$linked_data" 'rmdir /var/www/site-data/wp-content
  ln -s wpmh-private /var/www/site-data/wp-content'
expect_refusal 65 '/var/www/site-data/wp-content must be a directory' \
  -v "$linked_core:/opt/icool/wordpress" -v "$linked_data:/var/www/site-data"
in_volumes "$linked_core" "$linked_data" '
  test -L /var/www/site-data/wp-content
  test -z "$(find /var/www/site-data/wpmh-private -mindepth 1 -print -quit)"
' || fail 'a symlinked wp-content was followed into private storage'

# --- Core volume from 0.4.x: migrate, refuse empty content, refuse unknown ---
in_volumes "$core" "$data" 'ln -sfn /var/www/wp-content /opt/icool/wordpress/wp-content
  echo kept > /var/www/site-data/wp-content/uploads/layout-marker.txt'
site="$(start_site "$image" -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data")"
docker exec "$site" sh -ec '
  test "$(readlink /opt/icool/wordpress/wp-content)" = /var/www/site-data/wp-content
  test "$(stat -c "%U:%G" /opt/icool/wordpress/wp-content)" = www-data:www-data
  grep -qx kept /opt/icool/wordpress/wp-content/uploads/layout-marker.txt
' || fail 'legacy symlink was not migrated'
migration_log="$(docker logs "$site" 2>&1)"
grep -Fq 'migrated Core wp-content symlink' <<<"$migration_log" || fail 'migration was not logged'
docker rm -f -v "$site" >/dev/null

empty_data="$(new_volume empty-data)"
in_volumes "$core" "$empty_data" 'ln -sfn /var/www/wp-content /opt/icool/wordpress/wp-content'
expect_refusal 65 'move the existing wp-content into' -v "$core:/opt/icool/wordpress" -v "$empty_data:/var/www/site-data"
in_volumes "$core" "$empty_data" '
  test "$(readlink /opt/icool/wordpress/wp-content)" = /var/www/wp-content
  test -z "$(find /var/www/site-data/wp-content -mindepth 1 -print -quit 2>/dev/null)"
' || fail 'refused start still changed the volumes'

in_volumes "$core" "$data" 'ln -sfn /srv/elsewhere /opt/icool/wordpress/wp-content'
expect_refusal 65 'unexpected target' -v "$core:/opt/icool/wordpress" -v "$data:/var/www/site-data"
in_volumes "$core" "$data" 'test "$(readlink /opt/icool/wordpress/wp-content)" = /srv/elsewhere' ||
  fail 'unknown symlink target was overwritten'

# --- optional maintenance-agent settings ------------------------------------
defaults="$(platform_php)"
grep -qx 'WPMH_PRIVATE_STORAGE_DIR=undefined' <<<"$defaults" || fail 'WPMH_PRIVATE_STORAGE_DIR defined without configuration'
grep -qx 'WPMH_AGENT_SECRET=undefined' <<<"$defaults" || fail 'WPMH_AGENT_SECRET defined without configuration'
grep -qx 'WPMH_ALLOWED_HUB_IP=undefined' <<<"$defaults" || fail 'WPMH_ALLOWED_HUB_IP defined without configuration'
grep -qx 'ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC=undefined' <<<"$defaults" || fail 'FPM constant defined without the runtime file'

# A damaged runtime file must leave the constant undefined without a PHP error.
for damaged in '{"request_terminate_timeout_sec":-1}' '{"request_terminate_timeout_sec":"120"}' '{}' 'not json'; do
  printf '%s\n' "$damaged" > "$work_dir/fpm-runtime.json"
  chmod 0644 "$work_dir/fpm-runtime.json"
  damaged_result="$(platform_php -v "$work_dir/fpm-runtime.json:/run/icool/fpm-runtime.json:ro")" ||
    fail "platform configuration failed on a damaged runtime file: ${damaged}"
  grep -qx 'ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC=undefined' <<<"$damaged_result" ||
    fail "damaged runtime file was accepted: ${damaged}"
done

printf '  fixture-file-secret \n' > "$work_dir/secret"
chmod 0644 "$work_dir/secret"
configured="$(platform_php \
  -e WPMH_PRIVATE_STORAGE_DIR=/var/www/site-data/wpmh-private \
  -e WPMH_ALLOWED_HUB_IP=192.0.2.10 \
  -e WPMH_AGENT_SECRET=fixture-env-secret)"
grep -qx "WPMH_PRIVATE_STORAGE_DIR='/var/www/site-data/wpmh-private'" <<<"$configured" || fail 'WPMH_PRIVATE_STORAGE_DIR not defined'
grep -qx "WPMH_ALLOWED_HUB_IP='192.0.2.10'" <<<"$configured" || fail 'WPMH_ALLOWED_HUB_IP not defined'
grep -qx "WPMH_AGENT_SECRET='fixture-env-secret'" <<<"$configured" || fail 'WPMH_AGENT_SECRET not read from the variable'

from_file="$(platform_php -v "$work_dir/secret:/run/secrets/wpmh:ro" \
  -e WPMH_AGENT_SECRET_FILE=/run/secrets/wpmh -e WPMH_AGENT_SECRET=fixture-env-secret)"
grep -qx "WPMH_AGENT_SECRET='fixture-file-secret'" <<<"$from_file" || fail 'WPMH_AGENT_SECRET_FILE did not take precedence'

# An unusable secret file is reported once at startup and never per request.
secret_core="$(new_volume secret-core)"
secret_data="$(new_volume secret-data)"
site="$(start_site "$image" -v "$secret_core:/opt/icool/wordpress" -v "$secret_data:/var/www/site-data" \
  -e WPMH_AGENT_SECRET_FILE=/run/secrets/absent)"
secret_log="$(docker logs "$site" 2>&1)"
[[ "$(grep -c 'WPMH_AGENT_SECRET_FILE is set but the file is missing' <<<"$secret_log")" == 1 ]] ||
  fail 'unusable secret file was not reported exactly once at startup'
docker rm -f -v "$site" >/dev/null
site="$(start_site "$image" -v "$secret_core:/opt/icool/wordpress" -v "$secret_data:/var/www/site-data" \
  -v "$work_dir/secret:/run/secrets/wpmh:ro" -e WPMH_AGENT_SECRET_FILE=/run/secrets/wpmh)"
secret_log="$(docker logs "$site" 2>&1)"
if grep -q 'WPMH_AGENT_SECRET_FILE' <<<"$secret_log"; then fail 'usable secret file was reported as unusable'; fi
docker rm -f -v "$site" >/dev/null
# The startup report uses the platform configuration's own test, so the two can
# never disagree: a file PHP trims to nothing is reported, one it keeps is not.
secret_case() {
  local label="$1" expected="$2" mount="$3" target="$4" log reported state
  site="$(start_site "$image" -v "$secret_core:/opt/icool/wordpress" -v "$secret_data:/var/www/site-data" \
    -v "$mount:$target:ro" -e "WPMH_AGENT_SECRET_FILE=$target")"
  log="$(docker logs "$site" 2>&1)"
  docker rm -f -v "$site" >/dev/null
  reported=no
  if grep -q 'WPMH_AGENT_SECRET_FILE is set but' <<<"$log"; then reported=yes; fi
  state="$(platform_php -v "$mount:$target:ro" -e "WPMH_AGENT_SECRET_FILE=$target")"
  if [[ "$expected" == unusable ]]; then
    [[ "$reported" == yes ]] || fail "unusable secret file not reported at startup: ${label}"
    grep -qx 'WPMH_AGENT_SECRET=undefined' <<<"$state" || fail "constant defined from an unusable secret file: ${label}"
  else
    [[ "$reported" == no ]] || fail "usable secret file reported as unusable: ${label}"
    if grep -qx 'WPMH_AGENT_SECRET=undefined' <<<"$state"; then fail "constant not defined from a usable secret file: ${label}"; fi
  fi
}
printf ' \n\t\n' > "$work_dir/secret-blank"
printf '\0' > "$work_dir/secret-nul"
printf '\f' > "$work_dir/secret-formfeed"
mkdir "$work_dir/secret-dir"
chmod 0644 "$work_dir/secret-blank" "$work_dir/secret-nul" "$work_dir/secret-formfeed"
chmod 0755 "$work_dir/secret-dir"
secret_case 'whitespace only' unusable "$work_dir/secret-blank" /run/secrets/wpmh
secret_case 'NUL only' unusable "$work_dir/secret-nul" /run/secrets/wpmh
secret_case 'directory' unusable "$work_dir/secret-dir" /run/secrets/wpmh
secret_case 'form feed only, path with a space' usable "$work_dir/secret-formfeed" '/run/secrets/wp mh'

request_log="$(docker run --rm --entrypoint php -e WPMH_AGENT_SECRET_FILE=/run/secrets/absent "$image" \
  -d log_errors=1 -d error_log=/dev/stderr -r 'require "/usr/local/share/icool/wp-config-platform.php";' 2>&1)"
[[ -z "$request_log" ]] || fail 'platform configuration logs on every request for an unusable secret file'

missing_file="$(platform_php -e WPMH_AGENT_SECRET_FILE=/run/secrets/absent -e WPMH_AGENT_SECRET=fixture-env-secret)"
grep -qx 'WPMH_AGENT_SECRET=undefined' <<<"$missing_file" || fail 'missing secret file fell back to the plain variable'

# --- optional: real upgrade from, and rollback to, a 0.4.x image -------------
if [[ -n "$legacy_image" ]]; then
  legacy_core="$(new_volume legacy-core)"
  legacy_content="$(new_volume legacy-content)"
  upgraded_data="$(new_volume upgraded-data)"
  site="$(start_site "$legacy_image" -v "$legacy_core:/opt/icool/wordpress" -v "$legacy_content:/var/www/wp-content")"
  docker exec "$site" sh -ec 'echo legacy > /var/www/wp-content/uploads/legacy-marker.txt'
  docker rm -f -v "$site" >/dev/null

  expect_refusal 65 'move the existing wp-content into' -v "$legacy_core:/opt/icool/wordpress" -v "$upgraded_data:/var/www/site-data"
  docker run --rm --entrypoint sh -v "$legacy_content:/old:ro" -v "$upgraded_data:/new" "$image" -ec \
    'mkdir -p /new/wp-content && cp -a /old/. /new/wp-content/'
  site="$(start_site "$image" -v "$legacy_core:/opt/icool/wordpress" -v "$upgraded_data:/var/www/site-data")"
  docker exec "$site" sh -ec '
    test "$(readlink /opt/icool/wordpress/wp-content)" = /var/www/site-data/wp-content
    grep -qx legacy /opt/icool/wordpress/wp-content/uploads/legacy-marker.txt
  ' || fail 'real 0.4.x site did not upgrade'
  docker rm -f -v "$site" >/dev/null

  docker run --rm --entrypoint sh -v "$legacy_core:/opt/icool/wordpress" "$image" -ec \
    'ln -sfn /var/www/wp-content /opt/icool/wordpress/wp-content'
  site="$(start_site "$legacy_image" -v "$legacy_core:/opt/icool/wordpress" -v "$legacy_content:/var/www/wp-content")"
  docker exec "$site" grep -qx legacy /opt/icool/wordpress/wp-content/uploads/legacy-marker.txt ||
    fail 'rollback to the 0.4.x image lost the content'
  docker rm -f -v "$site" >/dev/null
  printf 'Real upgrade and rollback passed against %s\n' "$legacy_image"
fi

printf 'Site-data layout checks passed: %s\n' "$image"

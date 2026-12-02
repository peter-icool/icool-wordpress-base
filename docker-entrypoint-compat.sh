#!/usr/bin/env bash
set -Eeuo pipefail

# Compatibility entrypoint for callers that invoke the official WordPress
# image's `docker-entrypoint.sh php-fpm` form: route the managed startup instead.
requested_command="${1:-}"

case "$requested_command" in
  ""|php-fpm|php-fpm[0-9]*)
    exec /usr/local/bin/icool-startup
    ;;
  *)
    exec "$@"
    ;;
esac

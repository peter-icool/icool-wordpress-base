#!/usr/bin/env bash
set -Eeuo pipefail

requested_command="${1:-}"

case "$requested_command" in
  ""|apache2-foreground|php-fpm|php-fpm[0-9]*)
    if [[ "$requested_command" == "apache2-foreground" ]]; then
      printf '%s\n' \
        '[icool-entrypoint] translating Zeabur Apache compatibility command to icool-startup' \
        >&2
    fi
    exec /usr/local/bin/icool-startup
    ;;
  *)
    exec "$@"
    ;;
esac

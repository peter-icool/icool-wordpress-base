#!/usr/bin/env sh
set -eu

port="${PORT:-8080}"
curl -fsS --max-time 3 "http://127.0.0.1:${port}/healthz" | grep -qx 'ok'
curl -fsS --max-time 3 "http://127.0.0.1:${port}/fpm-ping" | grep -qx 'pong'
curl -fsS --max-time 3 "http://127.0.0.1:${port}/php-healthz" | grep -qx 'php-ok'

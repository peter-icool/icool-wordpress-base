#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

while IFS= read -r script; do
  bash -n "$script"
done < <(rg --files -g '*.sh' | sort)

while IFS= read -r php_file; do
  php -l "$php_file" >/dev/null
done < <(rg --files -g '*.php' | sort)

docker compose -f docker-compose.yml config --quiet
ruby scripts/validate-publication-privacy.rb
ruby scripts/test-publication-privacy.rb
git diff --check

printf 'Lint checks passed\n'

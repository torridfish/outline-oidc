#!/usr/bin/env bash
# Switch an initialized, single-workspace deployment to administrator invitations.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
[[ -f .env ]] || { echo 'Run setup.sh and sign in as the owner first.' >&2; exit 1; }

# Do not source .env or put secrets in command arguments or versioned files.
password=$(sed -n 's/^OIDC_LOOKUP_PASSWORD=//p' .env)
if [[ -z "$password" ]]; then
  password=$(openssl rand -hex 32)
elif [[ ! "$password" =~ ^[0-9a-f]{64}$ ]]; then
  echo 'Expected one generated OIDC_LOOKUP_PASSWORD in .env.' >&2
  exit 1
fi
tmp=$(mktemp .env.invites.XXXXXXXX)
trap 'rm -f "$tmp"' EXIT
awk '!/^OIDC_(ACCESS_MODE|LOOKUP_PASSWORD)=/' .env > "$tmp"
printf 'OIDC_ACCESS_MODE=outline\nOIDC_LOOKUP_PASSWORD=%s\n' "$password" >> "$tmp"
{
  printf '\\set lookup_password %s\n' "$password"
  cat access/reader.sql access/enable.sql
} | docker compose exec -T postgres psql -X -1 -f - -v ON_ERROR_STOP=1 -U outline -d outline
mv "$tmp" .env
echo 'Admin invitations enabled. Apply the proxy changes with docker compose up -d --build --no-deps oidc-proxy'

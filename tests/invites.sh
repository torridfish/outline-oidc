#!/usr/bin/env bash
# No production .env, OAuth credentials, mail, Cloudflare, ports or volumes.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
mkdir "$tmp"/{allowlist,oidc-proxy,tests}
cp .env.example setup.sh enable-invites.sh docker-compose.yml entrypoint.sh "$tmp/"
cp -R access "$tmp/"
cp allowlist/allowed-emails.example.txt "$tmp/allowlist/"
cp oidc-proxy/{Dockerfile,server.js,access.js,package*.json} "$tmp/oidc-proxy/"
cp tests/*.cjs "$tmp/tests/"
cd "$tmp"
export COMPOSE_PROJECT_NAME="outline-test-$(openssl rand -hex 6)"
export COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml
export COMPOSE_PROFILES="" DOMAIN=wiki.example.test
export GOOGLE_OAUTH_CLIENT_ID=test GOOGLE_OAUTH_CLIENT_SECRET=test
export GITHUB_OAUTH_CLIENT_ID=test GITHUB_OAUTH_CLIENT_SECRET=test
unset OIDC_ACCESS_MODE OIDC_LOOKUP_PASSWORD POSTGRES_PASSWORD OIDC_CLIENT_ID OIDC_PROXY_SIGNING_KEY
cleanup() {
  docker compose down -v --rmi local --timeout 2
  rm -rf "$tmp"
}
./setup.sh "$DOMAIN"
printf 'owner@example.com\nfile-only@example.com\n' > allowlist/allowed-emails.txt
cat > docker-compose.override.yml <<'YAML'
services:
  outline:
    healthcheck:
      interval: 2s
      start_period: 30s
    environment:
      ENABLE_UPDATES: "false"
      WEB_CONCURRENCY: "1"
  redis:
    healthcheck:
      interval: 2s
  oidc-proxy:
    volumes:
      - ./tests:/tests:ro
    environment:
      NODE_OPTIONS: --require=/tests/providers.cjs
networks:
  default:
    internal: true
YAML
trap cleanup EXIT
docker compose up -d --build --wait --wait-timeout 180 outline
if ./enable-invites.sh > /dev/null 2>preflight.log; then
  echo "Enabled invitations before the first sign-in" >&2
  exit 1
fi
grep -q 'Expected one workspace with an active administrator' preflight.log
run_test() {
  docker compose exec -T oidc-proxy node /tests/invites.cjs "$@"
}
run_test bootstrap > tests/legacy.json
./enable-invites.sh
./enable-invites.sh
docker compose up -d --no-deps --wait --wait-timeout 45 oidc-proxy
run_test
docker compose exec -T postgres psql -X -U outline -d outline -v ON_ERROR_STOP=1 <<'SQL'
DO $$
BEGIN
  IF EXISTS (
    SELECT FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','v','p')
      AND has_table_privilege('outline_oidc_reader', oid, 'SELECT,INSERT,UPDATE,DELETE')
  ) THEN
    RAISE EXCEPTION 'Proxy has direct table access';
  END IF;
  BEGIN
    INSERT INTO users(id) VALUES(gen_random_uuid());
    RAISE EXCEPTION 'Uninvited insert succeeded';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'An administrator invitation is required' THEN RAISE; END IF;
  END;
END $$;
REVOKE USAGE ON SCHEMA oidc_access FROM outline_oidc_reader;
SQL
run_test unavailable

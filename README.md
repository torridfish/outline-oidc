# outline-oidc

Self-host [Outline](https://www.getoutline.com/) with Google or GitHub sign-in through a Cloudflare Tunnel. Once the administrator has signed in, manage access in **Settings → Users**. An invitation allows that verified email to sign in. Revoking the invitation, suspending the user or deleting the account blocks access.

Outline includes [Google OAuth](https://docs.getoutline.com/s/hosting/doc/google-hOuvtCmTqQ) and [OIDC](https://docs.getoutline.com/s/hosting/doc/oidc-8CPBm6uC0I). The Google setup officially targets Workspace accounts, and Outline documents [Require invites](https://docs.getoutline.com/s/guide/doc/authentication-Wr4sfjvmL1) for cloud and licensed editions. The proxy keeps the existing OAuth callbacks, supports personal accounts and enforces administrator invitations on the pinned self-hosted version.

```mermaid
graph LR
    User --> CF[Cloudflare Tunnel]
    CF --> cloudflared
    cloudflared -->|/oidc-proxy/*| Proxy[oidc-proxy :9000]
    cloudflared -->|everything else| Outline[outline :3000]
    Outline --> PG[(PostgreSQL)]
    Outline --> Redis[(Redis)]
    Outline -->|token, userinfo: internal only| Proxy
    Proxy -->|membership lookup| PG
    Proxy -->|OAuth| Providers[GitHub / Google]
```

## Requirements

- Docker with Docker Compose v2, and `openssl`.
- A domain on Cloudflare (for the tunnel and DNS), and a hostname for the wiki, e.g. `docs.example.com`.
- A GitHub OAuth app and/or a Google OAuth client (both free).

## Quick start

```bash
git clone https://github.com/torridfish/outline-oidc.git
cd outline-oidc
./setup.sh docs.example.com     # writes .env with fresh secrets and the allowlist file
```

For a new workspace, follow the steps below. For an existing deployment, go to [Enable administrator invitations](#4-enable-administrator-invitations).

### 1. Create a login provider

Fill in at least one pair in `.env`. A provider with an empty client ID is hidden from the login page.

**GitHub** (Settings > Developer settings > OAuth Apps > New OAuth App)

- Homepage URL: `https://docs.example.com`
- Authorization callback URL: `https://docs.example.com/oidc-proxy/github/callback`
- Generate a client secret, then set `GITHUB_OAUTH_CLIENT_ID` and `GITHUB_OAUTH_CLIENT_SECRET`.

**Google** (Google Cloud Console > APIs & Services > Credentials > OAuth client ID, type "Web application")

- Authorized redirect URI: `https://docs.example.com/oidc-proxy/callback`
- Set `GOOGLE_OAUTH_CLIENT_ID` and `GOOGLE_OAUTH_CLIENT_SECRET`.

### 2. Create the tunnel

You need a browser once, for `tunnel login`.

```bash
cf() { docker run --rm -v "$PWD/.cloudflared":/home/nonroot/.cloudflared cloudflare/cloudflared:2026.11.0 "$@"; }
cf tunnel login
cf tunnel create outline                                  # prints the Tunnel ID
cf tunnel route dns outline docs.example.com
cp cloudflared/config.example.yml .cloudflared/config.yml # fill in <TUNNEL_ID> and <DOMAIN>
```

If you change the tunnel name, set `TUNNEL_NAME` in `.env` to match.

### 3. Bootstrap the administrator

Put **only your verified email** in `allowlist/allowed-emails.txt`. Use the primary verified email for GitHub. Run `docker compose up -d`, open `https://docs.example.com` and sign in. The first user becomes the administrator.

### 4. Enable administrator invitations

For an existing workspace, first review **Settings → Users** and back up the database. Active members keep their access. Pending invitations from an active administrator become usable even if missing from the file. Addresses found only in the old file are ignored. No users are imported and no invitations are sent by this migration.

```bash
./enable-invites.sh
docker compose up -d --build --no-deps --wait oidc-proxy
```

The script requires one workspace with an active administrator. It disables invitations by ordinary members, installs the membership check and a guard against automatic account creation, and writes `OIDC_ACCESS_MODE=outline` and a dedicated reader password to `.env`. It is safe to rerun. Deployments that have not run this step still use the original file allowlist.

- In **Settings → Users → Invite people**, enter the Google email or GitHub primary verified email. Choose **Viewer** for read and comment access or **Editor** for editing. Collection and document permissions still apply.
- Configure [SMTP](https://docs.getoutline.com/s/hosting/doc/smtp-cqCJyZGMIB) in `.env` and recreate Outline to deliver invitations by email. A pending invitation also works when the person visits the wiki directly and signs in with the matching provider.
- Use **Revoke invite** for a pending invitation, **Suspend user** for a reversible block, or **Delete user** to remove an account. Changes take effect without editing files or restarting containers. A new invitation for the same email has a new account ID.

## Optional: an MCP server for LLM agents

[better-outline-mcp](https://github.com/torridfish/better-outline-mcp) can serve `/mcp` with tools that are designed for LLM agents, in place of Outline's built-in MCP server. It is opt-in:

1. Set `COMPOSE_PROFILES=mcp` in `.env`.
2. Uncomment the `/mcp` rule in `.cloudflared/config.yml`.
3. Run `docker compose up -d`.

The Compose file pins the tag it builds from; update it the same way as the pinned images.

Outline stays the OAuth authorization server: an MCP client signs in as usual, and better-outline-mcp checks every token with Outline (`auth.info`) and calls the Outline API with the same token, so each user keeps their own permissions. The server stores no credentials.

## Configuration

Everything is in `.env` (see `.env.example`). The ones you may want to change:

| Variable | Purpose |
| --- | --- |
| `DOMAIN` | Public hostname of the wiki |
| `SITE_NAME` | Name shown on the login page |
| `TUNNEL_NAME` | Cloudflare tunnel to run (default `outline`) |
| `DEFAULT_LANGUAGE` | Outline's default UI language, e.g. `en_US`, `zh_TW` |
| `WEB_CONCURRENCY` | Outline worker count. Lower it on small machines. |
| `OIDC_ACCESS_MODE` | `file` for bootstrap or legacy deployments, `outline` for live membership |
| `OIDC_LOOKUP_PASSWORD` | Generated by `enable-invites.sh`. Keep it in the private `.env`. |

## Operations

```bash
docker compose logs -f oidc-proxy    # or outline, cloudflared, mcp
docker compose pull && docker compose up -d --force-recreate  # update (the Outline version is pinned in docker-compose.yml)
```

Login attempts are logged by the proxy as `ALLOWED (...)` or `DENIED (...)` with the email, which is the first place to look when someone cannot sign in.

The internal `/health` endpoint checks the membership source. Run `./tests/invites.sh` before upgrading Outline. It creates a disposable Compose project with an internal network, synthetic provider responses and a real Outline database. The tests cover admin bootstrap, migration, invitations, revocation, session access and lookup failures.

### Backup

```bash
./backup.sh
```

This writes `backup/<timestamp>/outline_db.sql.gz` (every document) and `outline_files.tar.gz` (uploads), and deletes backups older than `BACKUP_KEEP_DAYS` (default 14). It never touches git and deletes only its own timestamped folders, so `backup/` can safely be a clone of a private repo. Copy `backup/` off the machine yourself, for example to a **private** repo or object storage. Run it from cron if you want it daily:

```
0 3 * * * /path/to/outline-oidc/backup.sh >> /path/to/outline-oidc/backup.log 2>&1
```

### Restore

Set `B` to the backup folder. The following replaces the current database. Keep the original `.env` secure and restore it before starting. For invitation-managed workspaces, prepare the reader role before importing grants on a fresh PostgreSQL cluster, then rerun the installer after the import. Skip the two marked commands for file-only deployments.

```bash
B=backup/2026-01-01_030000
docker compose stop outline cloudflared oidc-proxy
docker compose up -d --wait postgres
docker compose exec -T postgres psql -X -U outline -d postgres -v ON_ERROR_STOP=1 < access/reader.sql  # invite mode
docker compose exec -T postgres psql -U outline -d postgres -c "DROP DATABASE outline;"
docker compose exec -T postgres psql -U outline -d postgres -c "CREATE DATABASE outline;"
gunzip -c "$B/outline_db.sql.gz" | docker compose exec -T postgres psql -X -v ON_ERROR_STOP=1 -U outline outline
./enable-invites.sh  # invite mode
gzip -dc $B/outline_files.tar.gz | docker compose run --rm -T --no-deps --entrypoint tar outline -C /var/lib/outline/data -xf -
docker compose up -d
```

### Adopt an existing deployment

Docker names volumes after the Compose project. To reuse the volumes of an older deployment, set `COMPOSE_PROJECT_NAME` in `.env` to its old project name, and keep its `SECRET_KEY`, `UTILS_SECRET`, `POSTGRES_PASSWORD` and `OIDC_PROXY_SIGNING_KEY`. Keep its access configuration. For a file-based deployment, move its allowlist to `allowlist/allowed-emails.txt` until step 4.

### Return to file mode

Review the private allowlist first. Stop `oidc-proxy` and `outline`, remove `OIDC_LOOKUP_PASSWORD` from `.env` and set `OIDC_ACCESS_MODE=file`. Run `docker compose exec -T postgres psql -X -U outline -d outline -v ON_ERROR_STOP=1 < access/disable.sql`, then `docker compose up -d --build outline`. This removes the insert guard and disables the reader. Member invitations stay off until an administrator changes the security setting.

## Security notes

- `cloudflared` is the only way in; no container publishes a port. Keep it that way, because the proxy's `/token` and `/userinfo` endpoints are meant to be reachable only from the Outline container. The tunnel config exposes `/oidc-proxy/*` only.
- When the optional MCP server is enabled, the tunnel also routes the two `/mcp` paths to it. It accepts exactly the tokens that Outline accepts: it checks each one with Outline (`auth.info`) and stores no credentials itself.
- In Outline mode the proxy checks the verified address and OIDC subject at the provider callback, code exchange, token refresh and userinfo request. A failed lookup returns 503. There is no cache or fallback to the old file. In file mode, also suspend existing sessions through Outline.
- `outline_oidc_reader` has permission to call only the membership lookup on Outline data. It receives no direct table grants. A trigger on `users` requires an active administrator as the inviter for new rows, even if an invitation is withdrawn during sign-in. This depends on the database schema in Outline 1.13.0. Test upgrades and restores before deploying them.
- Invitations control workspace accounts. Review existing public share links separately if documents must be private.
- `OIDC_PROXY_SIGNING_KEY` keeps sessions valid across restarts. Without it the proxy generates a temporary key and everyone is signed out on every restart. `setup.sh` generates one for you.
- The proxy keeps pending logins in memory, so restarting it during someone's sign-in makes that attempt fail once.
- `.env` holds every secret and is gitignored. `backup/` holds your documents and is gitignored too.

## License

[MIT](LICENSE)

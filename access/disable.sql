-- Stop the proxy and Outline first. Preserve users, invitations and team settings.
BEGIN;
SET LOCAL lock_timeout = '5s';
DROP TRIGGER IF EXISTS oidc_require_inviter ON public.users;
DROP FUNCTION IF EXISTS oidc_access.require_inviter();
DROP FUNCTION IF EXISTS oidc_access.lookup(text, text);
DROP SCHEMA IF EXISTS oidc_access;
ALTER ROLE outline_oidc_reader NOLOGIN PASSWORD NULL;
COMMIT;

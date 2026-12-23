-- Run through enable-invites.sh after the owner has signed in.
SET LOCAL lock_timeout = '5s';

-- Outline self-hosting uses a single workspace. Never mix accounts across teams,
-- or install a gate before there is an administrator who can invite people.
DO $$
BEGIN
  IF (SELECT count(*) FROM public.teams WHERE "deletedAt" IS NULL) <> 1 OR NOT EXISTS (
    SELECT FROM public.teams t JOIN public.users u ON u."teamId" = t.id
    WHERE t."deletedAt" IS NULL AND t."suspendedAt" IS NULL
      AND u.role = 'admin' AND u."lastActiveAt" IS NOT NULL
      AND u."deletedAt" IS NULL AND u."suspendedAt" IS NULL
  ) THEN
    RAISE EXCEPTION 'Expected one workspace with an active administrator';
  END IF;
END $$;

ALTER ROLE outline_oidc_reader LOGIN PASSWORD :'lookup_password';
ALTER ROLE outline_oidc_reader SET default_transaction_read_only = on;
CREATE SCHEMA IF NOT EXISTS oidc_access;
REVOKE ALL ON SCHEMA oidc_access FROM PUBLIC;

-- The proxy can ask about one verified identity at a time. No SELECT grants on
-- Outline tables, no access to documents, API keys or stored OAuth tokens.
CREATE OR REPLACE FUNCTION oidc_access.lookup(address text, subject text)
RETURNS TABLE (member_id uuid, linked boolean, created_at timestamptz)
LANGUAGE sql STABLE STRICT SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
  WITH identity AS (
    SELECT a."userId" AS id
    FROM public.user_authentications a
    JOIN public.authentication_providers p ON p.id = a."authenticationProviderId"
    JOIN public.users owner ON owner.id = a."userId"
    WHERE p.name = 'oidc' AND a."providerId" = subject AND owner."deletedAt" IS NULL
  )
  SELECT u.id, EXISTS (SELECT FROM identity WHERE id = u.id), u."createdAt"
  FROM public.users u JOIN public.teams t ON t.id = u."teamId"
  WHERE lower(u.email) = lower(address)
    AND u."deletedAt" IS NULL AND u."suspendedAt" IS NULL
    AND t."deletedAt" IS NULL AND t."suspendedAt" IS NULL
    AND (SELECT count(*) FROM public.teams WHERE "deletedAt" IS NULL) = 1
    AND (u."lastActiveAt" IS NOT NULL OR EXISTS (
      SELECT FROM public.users inviter
      WHERE inviter.id = u."invitedById" AND inviter."teamId" = t.id
        AND inviter.role = 'admin' AND inviter."lastActiveAt" IS NOT NULL
        AND inviter."deletedAt" IS NULL AND inviter."suspendedAt" IS NULL
    ))
    -- Outline first matches a returning OIDC subject, then looks up the email.
    AND NOT EXISTS (SELECT FROM identity WHERE id <> u.id);
$$;

REVOKE ALL ON FUNCTION oidc_access.lookup(text, text) FROM PUBLIC;
GRANT USAGE ON SCHEMA oidc_access TO outline_oidc_reader;
GRANT EXECUTE ON FUNCTION oidc_access.lookup(text, text) TO outline_oidc_reader;

UPDATE public.teams
SET preferences = coalesce(preferences, '{}') || '{"membersCanInvite":false}'::jsonb,
    "updatedAt" = now()
WHERE "deletedAt" IS NULL AND preferences->'membersCanInvite' IS DISTINCT FROM 'false'::jsonb;

-- Close the race where an invite is deleted after /userinfo but before
-- Outline provisions the user. Accepting an invite updates its existing row.
CREATE OR REPLACE FUNCTION oidc_access.require_inviter() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (
    SELECT FROM public.users WHERE id = NEW."invitedById" AND "teamId" = NEW."teamId"
      AND role = 'admin' AND "lastActiveAt" IS NOT NULL AND "deletedAt" IS NULL AND "suspendedAt" IS NULL
  ) THEN
    RAISE EXCEPTION 'An administrator invitation is required';
  END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE TRIGGER oidc_require_inviter BEFORE INSERT ON public.users
FOR EACH ROW EXECUTE FUNCTION oidc_access.require_inviter();

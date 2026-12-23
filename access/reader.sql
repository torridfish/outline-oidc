-- Roles belong to the cluster and are not part of pg_dump. Prepare a
-- non-login role for grants when restoring onto a new PostgreSQL cluster.
DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'outline_oidc_reader') THEN
    CREATE ROLE outline_oidc_reader NOLOGIN CONNECTION LIMIT 8;
    COMMENT ON ROLE outline_oidc_reader IS 'outline-oidc membership lookup';
  ELSIF NOT EXISTS (
    SELECT FROM pg_roles WHERE rolname = 'outline_oidc_reader'
      AND shobj_description(oid, 'pg_authid') = 'outline-oidc membership lookup'
      AND NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)
  ) THEN
    RAISE EXCEPTION 'Refusing to reuse an unrelated or privileged role';
  END IF;
END $$;

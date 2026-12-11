-- Security hardening after the postgres-meta exposure.
--
-- Why: docker/kong.yml used to route /pg/ to postgres-meta with no auth.
-- Behind Caddy that is https://<domain>/supabase/pg/query: unauthenticated
-- SQL as a superuser. At least one deployment was compromised through it.
-- The attacker installed a SQL-exec RPC, replaced is_admin() with
-- "RETURN true", turned off RLS, and created command-execution tables.
--
-- This migration re-asserts the security invariants that were tampered with.
-- It is idempotent and a no-op on a clean database. It does NOT make a
-- compromised database trustworthy again: an attacker with superuser SQL
-- can persist in ways no migration can enumerate. A compromised deployment
-- must still be rebuilt and its secrets rotated (see docs/SECURITY.md).

-- ---------------------------------------------------------------------------
-- 1. authenticator (PostgREST) may only switch to the API roles.
--    0001 used to grant it supabase_admin and supabase_auth_admin, so a JWT
--    with role=supabase_admin would run as a superuser through /rest/v1.
-- ---------------------------------------------------------------------------
DO $$ BEGIN REVOKE supabase_admin FROM authenticator;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'revoke supabase_admin from authenticator skipped: %', SQLERRM; END $$;
DO $$ BEGIN REVOKE supabase_auth_admin FROM authenticator;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'revoke supabase_auth_admin from authenticator skipped: %', SQLERRM; END $$;

-- ---------------------------------------------------------------------------
-- 2. Restore is_admin() to its source definition (0003_functions.sql).
--    Pin search_path: it is SECURITY DEFINER.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION is_admin() RETURNS BOOLEAN AS $$
BEGIN RETURN EXISTS (SELECT 1 FROM public.admin_users WHERE user_id = auth.uid() AND is_active = true); END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ---------------------------------------------------------------------------
-- 3. Re-enable RLS on every table that 0002_schema.sql protects.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'nodes', 'node_profiles', 'node_tip_configs', 'verifications', 'verified_nodes',
    'snapshots', 'node_snapshots', 'network_history', 'tips', 'admin_users',
    'banned_users', 'moderation_queue', 'audit_log', 'rate_limits', 'default_avatars',
    'admin_settings', 'alert_subscriptions', 'alert_history', 'api_keys', 'api_key_usage'
  ] LOOP
    IF EXISTS (
      SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = t AND c.relkind = 'r' AND NOT c.relrowsecurity
    ) THEN
      EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
      RAISE WARNING 'SECURITY: RLS was disabled on public.%, re-enabled', t;
    END IF;
  END LOOP;
END $$;

-- Anonymous callers never need admin_users. Authenticated keeps its grant:
-- the admin middleware reads its own row, gated by RLS.
REVOKE ALL ON TABLE public.admin_users FROM anon;

-- ---------------------------------------------------------------------------
-- 4. Neutralize known backdoor objects from the incident.
--    Revoke access instead of dropping, so the evidence stays for forensics.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  f REGPROCEDURE;
  t REGCLASS;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname IN ('zzsj', 'x6716_scan')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role', f);
    RAISE WARNING 'SECURITY: backdoor function % found, EXECUTE revoked. Treat this database as compromised.', f;
  END LOOP;

  FOR t IN
    SELECT c.oid::regclass FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname IN ('cmd_ctl', 'c509', 'sql509', 'cmd_out', 'pw1836', 'pw_out', 'pwn_out386')
  LOOP
    EXECUTE format('REVOKE ALL ON TABLE %s FROM PUBLIC, anon, authenticated, service_role', t);
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %s DISABLE TRIGGER USER', t);
    RAISE WARNING 'SECURITY: backdoor table % found, access revoked. Treat this database as compromised.', t;
  END LOOP;
END $$;

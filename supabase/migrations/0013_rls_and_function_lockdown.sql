-- Close direct-API write paths that skip the web app's checks.
--
-- Why: the anon key is public and sign-up is open, so anyone can call
-- PostgREST (/rest/v1) directly with their own user JWT. RLS is the only
-- check on that path. Several policies only checked auth.uid() = user_id,
-- which let a user write rows for nodes they do not own.

-- ---------------------------------------------------------------------------
-- 1. Functions: Postgres grants EXECUTE to PUBLIC by default, and 0001 also
--    grants it to anon/authenticated. Only the service role (crawler, API
--    server) may run these.
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER with no admin check: any caller could rewrite admin_settings.
-- The API calls it through the service-role client after isUserAdmin().
REVOKE ALL ON FUNCTION update_admin_setting(TEXT, JSONB, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION update_admin_setting(TEXT, JSONB, UUID) TO service_role;

-- Maintenance jobs: full-table work, an easy DoS when callable by anyone.
REVOKE ALL ON FUNCTION calculate_node_metrics(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION calculate_all_node_metrics() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION save_network_snapshot(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION calculate_node_metrics(UUID) TO service_role;
GRANT EXECUTE ON FUNCTION calculate_all_node_metrics() TO service_role;
GRANT EXECUTE ON FUNCTION save_network_snapshot(TEXT) TO service_role;

-- SECURITY DEFINER trigger: pin search_path.
ALTER FUNCTION sync_tips_enabled() SET search_path = public, pg_temp;

-- ---------------------------------------------------------------------------
-- 2. node_tip_configs: only the verified owner of a node may set where its
--    tips go. Before, any user could register their own wallet on any node.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can insert own tip configs" ON node_tip_configs;
CREATE POLICY "Users can insert own tip configs" ON node_tip_configs FOR INSERT
  WITH CHECK (
    auth.uid() = user_id
    AND EXISTS (SELECT 1 FROM verified_nodes v WHERE v.node_id = node_tip_configs.node_id AND v.user_id = auth.uid())
  );

DROP POLICY IF EXISTS "Users can update own tip configs" ON node_tip_configs;
CREATE POLICY "Users can update own tip configs" ON node_tip_configs FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (
    auth.uid() = user_id
    AND EXISTS (SELECT 1 FROM verified_nodes v WHERE v.node_id = node_tip_configs.node_id AND v.user_id = auth.uid())
  );

-- ---------------------------------------------------------------------------
-- 3. node_profiles: the app writes profiles only through the service role,
--    so changes go through moderation. Direct user writes skipped moderation
--    (e.g. moderation_status = 'approved') and allowed profiles on any node.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can insert own profiles" ON node_profiles;
DROP POLICY IF EXISTS "Users can update own profiles" ON node_profiles;
DROP POLICY IF EXISTS "Users can delete own profiles" ON node_profiles;

-- ---------------------------------------------------------------------------
-- 4. api_keys: keys are created and changed only through the service role.
--    "FOR ALL" let a user insert a key with any scopes and rate limit.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can manage own API keys" ON api_keys;

-- ---------------------------------------------------------------------------
-- 5. tips: nothing in the app inserts tips as a user. An open INSERT let
--    anyone (even logged out) add fake tips.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Anyone can insert tips" ON tips;

-- ---------------------------------------------------------------------------
-- 6. verifications: a new verification always starts as pending.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can create verifications" ON verifications;
CREATE POLICY "Users can create verifications" ON verifications FOR INSERT
  WITH CHECK (auth.uid() = user_id AND status = 'pending');

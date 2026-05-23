-- REVIEW-ONLY corrective migration for already-replayed environments.
-- Gate 4A baseline - corrective grant cleanup for customer_requests + joins.
--
-- Context:
--   Supabase's default privileges on the `public` schema grant ALL
--   table privileges to anon, authenticated, and PUBLIC on newly
--   created tables. 0043_gate4a_rls_grants.sql only revoked
--   INSERT/UPDATE/DELETE, so TRUNCATE, REFERENCES, TRIGGER, and
--   (on PG17) MAINTAIN leaked through on all 10 Gate 4A tables.
--
--   TRUNCATE bypasses Row-Level Security entirely. PostgreSQL 17's
--   MAINTAIN covers VACUUM/ANALYZE/CLUSTER/REINDEX/LOCK TABLE - a
--   tenant-wide DoS surface. None of these are client capabilities.
--
--   Server flows (RPCs in 0052+) go through service_role (bypasses RLS
--   and retains default ALL grants), so approved server flows are
--   unaffected by this revoke.
--
--   This corrective MUST be applied before Gate 4A RPC (0052+).
--
-- Safety:
--   - No RLS policy changes.
--   - No schema/data changes.
--   - service_role privileges untouched.
--   - Client SELECT preserved (granted explicitly in 0043).
--   - anon stays deny-by-default.
--   - Idempotent: REVOKE on already-revoked privileges is a no-op.

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE
    public.customer_requests,
    public.customer_request_areas_preferred,
    public.customer_request_areas_excluded,
    public.customer_request_property_types,
    public.customer_request_room_counts,
    public.customer_request_purposes,
    public.customer_request_building_age_prefs,
    public.customer_request_floor_prefs,
    public.customer_request_features_required,
    public.customer_request_features_excluded
  FROM anon, authenticated, PUBLIC;

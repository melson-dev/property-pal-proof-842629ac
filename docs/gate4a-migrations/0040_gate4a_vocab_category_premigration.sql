-- Gate 4A — Pre-migration: extend vocabulary_terms category allow-list
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Purpose:
--   Add 'customer_request_status' to public.vocabulary_terms_category_chk.
--   MUST run BEFORE 0041 (customer_requests table) because that table
--   references vocabulary_terms rows with category='customer_request_status'.
--
-- Safety:
--   - Does NOT remove or rename any existing category.
--   - Preserves all categories from Gate 4-0:
--       property_type, room_count, purpose, building_age_bucket, floor_preference
--   - Only appends the new value.
--
-- Idempotency:
--   - Drops the existing constraint by name, then re-adds with the same name.

BEGIN;

ALTER TABLE public.vocabulary_terms
  DROP CONSTRAINT IF EXISTS vocabulary_terms_category_chk;

ALTER TABLE public.vocabulary_terms
  ADD CONSTRAINT vocabulary_terms_category_chk
  CHECK (category = ANY (ARRAY[
    'property_type'::text,
    'room_count'::text,
    'purpose'::text,
    'building_age_bucket'::text,
    'floor_preference'::text,
    'customer_request_status'::text
  ]));

COMMIT;

-- Post-migration assertion (informational; real tests live in 0047):
--   SELECT 'customer_request_status' = ANY (
--     regexp_matches(
--       pg_get_constraintdef(c.oid),
--       'customer_request_status', 'g'
--     )::text[]
--   )
--   FROM pg_constraint c
--   WHERE c.conname = 'vocabulary_terms_category_chk';

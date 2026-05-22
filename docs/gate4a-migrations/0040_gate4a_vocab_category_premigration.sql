-- Gate 4A — Pre-migration: extend vocabulary_terms category allow-list
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Purpose:
--   Add 'customer_request_status' to public.vocabulary_terms_category_chk.
--   MUST run BEFORE 0041 (customer_requests table) because that table
--   references vocabulary_terms rows with category='customer_request_status'.
--
-- Hardened replacement strategy (no silent drift):
--   Before dropping/recreating the CHECK constraint, assert:
--     1. Exactly one CHECK constraint named vocabulary_terms_category_chk
--        exists on public.vocabulary_terms.
--     2. That CHECK contains ALL current Gate 4-0 categories:
--          property_type, room_count, purpose, building_age_bucket,
--          floor_preference.
--     3. That CHECK does NOT already contain 'customer_request_status'
--        (idempotent re-run would otherwise indicate drift; explicit
--        decision required before relaxing this).
--   On failure, raise typed errors:
--     - gate4a.vocab_category_check_missing   (constraint not found)
--     - gate4a.vocab_category_check_ambiguous (more than one match)
--     - gate4a.vocab_category_check_drift     (categories missing OR
--                                              customer_request_status
--                                              already present)
--   Then DROP CONSTRAINT (without IF EXISTS) and ADD CONSTRAINT with the
--   same name, preserving all Gate 4-0 categories and appending
--   'customer_request_status'.

BEGIN;

DO $gate4a_premig$
DECLARE
  v_count        int;
  v_def          text;
  v_missing      text[] := ARRAY[]::text[];
  v_required     text[] := ARRAY[
                    'property_type',
                    'room_count',
                    'purpose',
                    'building_age_bucket',
                    'floor_preference'
                  ];
  v_cat          text;
BEGIN
  -- (1) Locate the CHECK constraint by name on public.vocabulary_terms.
  SELECT count(*), max(pg_get_constraintdef(c.oid))
    INTO v_count, v_def
  FROM pg_constraint c
  JOIN pg_class    t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public'
    AND t.relname = 'vocabulary_terms'
    AND c.conname = 'vocabulary_terms_category_chk'
    AND c.contype = 'c';

  IF v_count = 0 THEN
    RAISE EXCEPTION 'gate4a.vocab_category_check_missing: vocabulary_terms_category_chk not found on public.vocabulary_terms';
  ELSIF v_count > 1 THEN
    RAISE EXCEPTION 'gate4a.vocab_category_check_ambiguous: multiple CHECKs named vocabulary_terms_category_chk on public.vocabulary_terms (count=%)', v_count;
  END IF;

  -- (2) All Gate 4-0 categories must be present in the existing CHECK.
  FOREACH v_cat IN ARRAY v_required LOOP
    IF position(quote_literal(v_cat) IN v_def) = 0 THEN
      v_missing := v_missing || v_cat;
    END IF;
  END LOOP;

  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4a.vocab_category_check_drift: existing CHECK is missing required Gate 4-0 categories: %; def=%',
      v_missing, v_def;
  END IF;

  -- (3) Must not already include customer_request_status.
  IF position(quote_literal('customer_request_status') IN v_def) > 0 THEN
    RAISE EXCEPTION 'gate4a.vocab_category_check_drift: customer_request_status is already present in vocabulary_terms_category_chk; def=%', v_def;
  END IF;
END
$gate4a_premig$;

-- Assertions passed. Replace the constraint with the same name, preserving
-- all Gate 4-0 categories and appending 'customer_request_status'.
ALTER TABLE public.vocabulary_terms
  DROP CONSTRAINT vocabulary_terms_category_chk;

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

-- Gate 4B — Pre-migration: extend vocabulary_terms_category_chk
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Purpose:
--   Append the single NEW category 'property_status' to
--   public.vocabulary_terms_category_chk while asserting/preserving every
--   currently-present category. MUST run BEFORE 0071 (status seed) and
--   0073 (properties table), both of which assume 'property_status' is a
--   permitted category value.
--
-- Categories currently expected to exist (Gate 4-0 + Gate 4A baseline):
--   property_type, room_count, purpose, building_age_bucket,
--   floor_preference, customer_request_status
--
-- Drift-guard contract (mirrors Gate 4A 0040):
--   * Exactly one CHECK named vocabulary_terms_category_chk on
--     public.vocabulary_terms.
--   * The CHECK contains EVERY required-existing category
--     (drift => abort, do not silently re-add).
--   * The CHECK does NOT already contain 'property_status'
--     (idempotent-replay => abort, surface drift instead of silently
--     succeeding).
--   * The user-specified subset { property_type, room_count,
--     building_age_bucket } is explicitly re-asserted by name as the
--     Gate 4B minimum-preservation contract.
--
-- Typed errors raised:
--   gate4b.vocab_category_check_missing      (constraint not found)
--   gate4b.vocab_category_check_ambiguous    (more than one match)
--   gate4b.vocab_category_check_drift        (categories missing OR
--                                             property_status already
--                                             present)
--
-- After assertions: DROP + ADD with same constraint name. The new CHECK
-- preserves every currently-present category and appends 'property_status'.
-- No data writes. No INSERT. No grants. No triggers.

BEGIN;

DO $gate4b_vocab_pre$
DECLARE
  v_count             int;
  v_def               text;
  v_existing_required text[] := ARRAY[
                          'property_type',
                          'room_count',
                          'purpose',
                          'building_age_bucket',
                          'floor_preference',
                          'customer_request_status'
                        ];
  v_gate4b_minimum    text[] := ARRAY[
                          'property_type',
                          'room_count',
                          'building_age_bucket'
                        ];
  v_missing           text[] := ARRAY[]::text[];
  v_cat               text;
BEGIN
  -- (1) Locate the CHECK constraint by name.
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
    RAISE EXCEPTION 'gate4b.vocab_category_check_missing: vocabulary_terms_category_chk not found on public.vocabulary_terms';
  ELSIF v_count > 1 THEN
    RAISE EXCEPTION 'gate4b.vocab_category_check_ambiguous: multiple CHECKs named vocabulary_terms_category_chk (count=%)', v_count;
  END IF;

  -- (2) Every currently-expected category must remain present.
  FOREACH v_cat IN ARRAY v_existing_required LOOP
    IF position(quote_literal(v_cat) IN v_def) = 0 THEN
      v_missing := v_missing || v_cat;
    END IF;
  END LOOP;

  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.vocab_category_check_drift: existing CHECK is missing required pre-Gate-4B categories: %; def=%',
      v_missing, v_def;
  END IF;

  -- (2b) Re-assert the user-specified Gate 4B minimum preservation subset.
  v_missing := ARRAY[]::text[];
  FOREACH v_cat IN ARRAY v_gate4b_minimum LOOP
    IF position(quote_literal(v_cat) IN v_def) = 0 THEN
      v_missing := v_missing || v_cat;
    END IF;
  END LOOP;
  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.vocab_category_check_drift: Gate 4B minimum-preservation categories missing from CHECK: %; def=%',
      v_missing, v_def;
  END IF;

  -- (3) Must not already include property_status.
  IF position(quote_literal('property_status') IN v_def) > 0 THEN
    RAISE EXCEPTION 'gate4b.vocab_category_check_drift: property_status is already present in vocabulary_terms_category_chk; def=%', v_def;
  END IF;
END;
$gate4b_vocab_pre$;

-- Assertions passed. Replace the constraint with the same name, preserving
-- all currently-present categories and appending 'property_status'.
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
    'customer_request_status'::text,
    'property_status'::text
  ]));

-- Post-flight: assert exactly one CHECK now exists and includes
-- property_status plus every required-existing category.
DO $gate4b_vocab_post$
DECLARE
  v_count             int;
  v_def               text;
  v_required_post     text[] := ARRAY[
                          'property_type',
                          'room_count',
                          'purpose',
                          'building_age_bucket',
                          'floor_preference',
                          'customer_request_status',
                          'property_status'
                        ];
  v_missing           text[] := ARRAY[]::text[];
  v_cat               text;
BEGIN
  SELECT count(*), max(pg_get_constraintdef(c.oid))
    INTO v_count, v_def
  FROM pg_constraint c
  JOIN pg_class    t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public'
    AND t.relname = 'vocabulary_terms'
    AND c.conname = 'vocabulary_terms_category_chk'
    AND c.contype = 'c';

  IF v_count <> 1 OR v_def IS NULL THEN
    RAISE EXCEPTION 'gate4b.vocab_category_check_post_missing_or_ambiguous: count=%, def=%', v_count, v_def;
  END IF;

  FOREACH v_cat IN ARRAY v_required_post LOOP
    IF position(quote_literal(v_cat) IN v_def) = 0 THEN
      v_missing := v_missing || v_cat;
    END IF;
  END LOOP;
  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.vocab_category_check_post_drift: post-apply CHECK missing categories: %; def=%',
      v_missing, v_def;
  END IF;
END;
$gate4b_vocab_post$;

COMMIT;

-- End of Gate 4B vocab category pre-migration (review-only).
-- No data writes. No app_events. No grants. No triggers.

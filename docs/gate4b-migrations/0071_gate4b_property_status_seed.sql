-- Gate 4B — Seed property_status vocabulary terms
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Purpose:
--   Seed exactly FIVE active rows under
--   vocabulary_terms.category = 'property_status' (Turkish labels) so the
--   Gate 4B server_gate4b_property_create RPC can resolve _status_slug
--   default 'active' to an active status_term_id.
--
-- Slugs / label_keys (v4 locked, planning §4):
--   active   -> property_status.active   -> "Aktif"
--   passive  -> property_status.passive  -> "Pasif"
--   sold     -> property_status.sold     -> "Satıldı"
--   rented   -> property_status.rented   -> "Kiralandı"
--   archived -> property_status.archived -> "Arşiv"
--
-- Display labels are produced by the i18n layer using label_key. Seed
-- carries the i18n key only; raw Turkish strings are NOT stored in the
-- database row.
--
-- Decisions (mirrors Gate 4A 0048):
--   - If a target slug exists deprecated_at IS NOT NULL -> ABORT
--     (no auto-restore; explicit admin action required in a separate PR).
--   - ON CONFLICT DO NOTHING (no DO UPDATE): existing rows that pass
--     Phase A are known-good; we do not bump updated_at.
--   - Scope: property_status ONLY. property_type / room_count /
--     building_age_bucket seeds are a separate reviewed pack.

BEGIN;

-- ---------------------------------------------------------------------------
-- Phase A — Pre-flight assertions
-- ---------------------------------------------------------------------------
DO $seed_pre$
DECLARE
  v_chk_count       int;
  v_chk_def         text;
  v_unexpected      text[];
  v_deprecated      text[];
  v_drift           text[];
  v_expected_slugs  text[] := ARRAY['active','passive','sold','rented','archived'];
  r                 record;
BEGIN
  -- (A.1) vocabulary_terms_category_chk exists and includes property_status.
  SELECT count(*), max(pg_get_constraintdef(c.oid))
    INTO v_chk_count, v_chk_def
  FROM pg_constraint c
  JOIN pg_class    t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public'
    AND t.relname = 'vocabulary_terms'
    AND c.conname = 'vocabulary_terms_category_chk'
    AND c.contype = 'c';

  IF v_chk_count = 0
     OR v_chk_def IS NULL
     OR position(quote_literal('property_status') IN v_chk_def) = 0
  THEN
    RAISE EXCEPTION
      'gate4b_seed.category_missing: vocabulary_terms_category_chk does not include property_status; def=%',
      v_chk_def;
  END IF;

  -- (A.2) No unexpected ACTIVE rows under this category.
  SELECT array_agg(slug ORDER BY slug)
    INTO v_unexpected
  FROM public.vocabulary_terms
  WHERE category = 'property_status'
    AND deprecated_at IS NULL
    AND slug <> ALL (v_expected_slugs);

  IF v_unexpected IS NOT NULL AND array_length(v_unexpected, 1) > 0 THEN
    RAISE EXCEPTION
      'gate4b_seed.unexpected_active_rows: extra active slugs present in property_status: %',
      v_unexpected;
  END IF;

  -- (A.3) Any target slug present as DEPRECATED -> abort.
  SELECT array_agg(slug ORDER BY slug)
    INTO v_deprecated
  FROM public.vocabulary_terms
  WHERE category = 'property_status'
    AND slug = ANY (v_expected_slugs)
    AND deprecated_at IS NOT NULL;

  IF v_deprecated IS NOT NULL AND array_length(v_deprecated, 1) > 0 THEN
    RAISE EXCEPTION
      'gate4b_seed.deprecated_target_slug: target slug(s) exist as deprecated and will not be auto-restored: %',
      v_deprecated;
  END IF;

  -- (A.4) Existing ACTIVE target rows must match expected label_key + sort_order.
  v_drift := ARRAY[]::text[];
  FOR r IN
    SELECT vt.slug, vt.label_key, vt.sort_order,
           exp.label_key  AS expected_label_key,
           exp.sort_order AS expected_sort_order
    FROM public.vocabulary_terms vt
    JOIN (VALUES
            ('active'::text,   'property_status.active'::text,   10),
            ('passive',        'property_status.passive',        20),
            ('sold',           'property_status.sold',           30),
            ('rented',         'property_status.rented',         40),
            ('archived',       'property_status.archived',       50)
         ) AS exp(slug, label_key, sort_order)
      ON exp.slug = vt.slug
    WHERE vt.category = 'property_status'
      AND vt.deprecated_at IS NULL
  LOOP
    IF r.label_key IS DISTINCT FROM r.expected_label_key
       OR r.sort_order IS DISTINCT FROM r.expected_sort_order THEN
      v_drift := v_drift || format(
        '%s(label_key=%L expected %L, sort_order=%s expected %s)',
        r.slug, r.label_key, r.expected_label_key,
        r.sort_order, r.expected_sort_order
      );
    END IF;
  END LOOP;

  IF array_length(v_drift, 1) IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4b_seed.label_or_sort_drift: existing active target row(s) drift from expected values: %',
      v_drift;
  END IF;
END;
$seed_pre$;

-- ---------------------------------------------------------------------------
-- Phase B — Upsert (DO NOTHING) the five target rows.
-- ---------------------------------------------------------------------------
INSERT INTO public.vocabulary_terms (category, slug, label_key, sort_order)
VALUES
  ('property_status', 'active',   'property_status.active',   10),
  ('property_status', 'passive',  'property_status.passive',  20),
  ('property_status', 'sold',     'property_status.sold',     30),
  ('property_status', 'rented',   'property_status.rented',   40),
  ('property_status', 'archived', 'property_status.archived', 50)
ON CONFLICT (category, slug) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Phase C — Post-flight assertions
-- ---------------------------------------------------------------------------
DO $seed_post$
DECLARE
  v_active_count    int;
  v_active_slugs    text[];
  v_expected_slugs  text[] := ARRAY['active','archived','passive','rented','sold']; -- sorted
  v_bad             text[];
  r                 record;
BEGIN
  -- (C.1) Exactly 5 active rows.
  SELECT count(*) INTO v_active_count
  FROM public.vocabulary_terms
  WHERE category = 'property_status'
    AND deprecated_at IS NULL;

  IF v_active_count <> 5 THEN
    RAISE EXCEPTION
      'gate4b_seed.post_count_mismatch: expected 5 active rows in property_status, got %',
      v_active_count;
  END IF;

  -- (C.2) Exact active slug set.
  SELECT array_agg(slug ORDER BY slug)
    INTO v_active_slugs
  FROM public.vocabulary_terms
  WHERE category = 'property_status'
    AND deprecated_at IS NULL;

  IF v_active_slugs IS DISTINCT FROM v_expected_slugs THEN
    RAISE EXCEPTION
      'gate4b_seed.post_slug_set_mismatch: active slug set % does not match expected %',
      v_active_slugs, v_expected_slugs;
  END IF;

  -- (C.3) Each target row has expected label_key + sort_order.
  v_bad := ARRAY[]::text[];
  FOR r IN
    SELECT vt.slug, vt.label_key, vt.sort_order,
           exp.label_key  AS expected_label_key,
           exp.sort_order AS expected_sort_order
    FROM public.vocabulary_terms vt
    JOIN (VALUES
            ('active'::text,   'property_status.active'::text,   10),
            ('passive',        'property_status.passive',        20),
            ('sold',           'property_status.sold',           30),
            ('rented',         'property_status.rented',         40),
            ('archived',       'property_status.archived',       50)
         ) AS exp(slug, label_key, sort_order)
      ON exp.slug = vt.slug
    WHERE vt.category = 'property_status'
      AND vt.deprecated_at IS NULL
  LOOP
    IF r.label_key IS DISTINCT FROM r.expected_label_key
       OR r.sort_order IS DISTINCT FROM r.expected_sort_order THEN
      v_bad := v_bad || format(
        '%s(label_key=%L expected %L, sort_order=%s expected %s)',
        r.slug, r.label_key, r.expected_label_key,
        r.sort_order, r.expected_sort_order
      );
    END IF;
  END LOOP;

  IF array_length(v_bad, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b_seed.post_value_mismatch: %', v_bad;
  END IF;
END;
$seed_post$;

COMMIT;

-- End of Gate 4B property_status seed (review-only).
-- No app_events. No CHECK change. No RPC. No grants change. No UI.
-- property_type / room_count / building_age_bucket seeds are out of scope.

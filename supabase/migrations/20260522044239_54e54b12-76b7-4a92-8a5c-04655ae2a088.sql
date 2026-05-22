-- Gate 4A — Seed customer_request_status vocabulary terms
-- Codex-approved decisions:
--   O-1: Abort if any target slug exists deprecated (no auto-restore).
--   O-2: label_key shape = 'customer_request_status.<slug>'.
--   O-3: No convenience view.
--   O-4: ON CONFLICT DO NOTHING (no DO UPDATE) — preserves updated_at on re-run.
--
-- Out of scope: no app_events insert, no CHECK change, no RPC, no GRANT/REVOKE,
-- no client write path, no Gate 4B / Memory / Activities work.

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
  v_expected_slugs  text[] := ARRAY['open','paused','fulfilled','cancelled'];
  r                 record;
BEGIN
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
     OR position(quote_literal('customer_request_status') IN v_chk_def) = 0
  THEN
    RAISE EXCEPTION
      'gate4a_seed.category_missing: vocabulary_terms_category_chk does not include customer_request_status; def=%',
      v_chk_def;
  END IF;

  SELECT array_agg(slug ORDER BY slug)
    INTO v_unexpected
  FROM public.vocabulary_terms
  WHERE category = 'customer_request_status'
    AND deprecated_at IS NULL
    AND slug <> ALL (v_expected_slugs);

  IF v_unexpected IS NOT NULL AND array_length(v_unexpected, 1) > 0 THEN
    RAISE EXCEPTION
      'gate4a_seed.unexpected_active_rows: extra active slugs present in customer_request_status: %',
      v_unexpected;
  END IF;

  SELECT array_agg(slug ORDER BY slug)
    INTO v_deprecated
  FROM public.vocabulary_terms
  WHERE category = 'customer_request_status'
    AND slug = ANY (v_expected_slugs)
    AND deprecated_at IS NOT NULL;

  IF v_deprecated IS NOT NULL AND array_length(v_deprecated, 1) > 0 THEN
    RAISE EXCEPTION
      'gate4a_seed.deprecated_target_slug: target slug(s) exist as deprecated and will not be auto-restored: %',
      v_deprecated;
  END IF;

  v_drift := ARRAY[]::text[];
  FOR r IN
    SELECT vt.slug, vt.label_key, vt.sort_order,
           exp.label_key AS expected_label_key,
           exp.sort_order AS expected_sort_order
    FROM public.vocabulary_terms vt
    JOIN (VALUES
            ('open'::text,      'customer_request_status.open'::text,      10),
            ('paused',          'customer_request_status.paused',          20),
            ('fulfilled',       'customer_request_status.fulfilled',       30),
            ('cancelled',       'customer_request_status.cancelled',       40)
         ) AS exp(slug, label_key, sort_order)
      ON exp.slug = vt.slug
    WHERE vt.category = 'customer_request_status'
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
      'gate4a_seed.label_or_sort_drift: existing active target row(s) drift from expected values: %',
      v_drift;
  END IF;
END;
$seed_pre$;

-- ---------------------------------------------------------------------------
-- Phase B — Upsert (DO NOTHING) the four target rows.
-- ---------------------------------------------------------------------------
INSERT INTO public.vocabulary_terms (category, slug, label_key, sort_order)
VALUES
  ('customer_request_status', 'open',      'customer_request_status.open',      10),
  ('customer_request_status', 'paused',    'customer_request_status.paused',    20),
  ('customer_request_status', 'fulfilled', 'customer_request_status.fulfilled', 30),
  ('customer_request_status', 'cancelled', 'customer_request_status.cancelled', 40)
ON CONFLICT (category, slug) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Phase C — Post-flight assertions
-- ---------------------------------------------------------------------------
DO $seed_post$
DECLARE
  v_active_count    int;
  v_active_slugs    text[];
  v_expected_slugs  text[] := ARRAY['cancelled','fulfilled','open','paused'];
  v_bad             text[];
  r                 record;
BEGIN
  SELECT count(*) INTO v_active_count
  FROM public.vocabulary_terms
  WHERE category = 'customer_request_status'
    AND deprecated_at IS NULL;

  IF v_active_count <> 4 THEN
    RAISE EXCEPTION
      'gate4a_seed.post_count_mismatch: expected 4 active rows in customer_request_status, got %',
      v_active_count;
  END IF;

  SELECT array_agg(slug ORDER BY slug)
    INTO v_active_slugs
  FROM public.vocabulary_terms
  WHERE category = 'customer_request_status'
    AND deprecated_at IS NULL;

  IF v_active_slugs IS DISTINCT FROM v_expected_slugs THEN
    RAISE EXCEPTION
      'gate4a_seed.post_slug_set_mismatch: active slug set % does not match expected %',
      v_active_slugs, v_expected_slugs;
  END IF;

  v_bad := ARRAY[]::text[];
  FOR r IN
    SELECT vt.slug, vt.label_key, vt.sort_order,
           exp.label_key  AS expected_label_key,
           exp.sort_order AS expected_sort_order
    FROM public.vocabulary_terms vt
    JOIN (VALUES
            ('open'::text,      'customer_request_status.open'::text,      10),
            ('paused',          'customer_request_status.paused',          20),
            ('fulfilled',       'customer_request_status.fulfilled',       30),
            ('cancelled',       'customer_request_status.cancelled',       40)
         ) AS exp(slug, label_key, sort_order)
      ON exp.slug = vt.slug
    WHERE vt.category = 'customer_request_status'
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
    RAISE EXCEPTION
      'gate4a_seed.post_value_mismatch: %', v_bad;
  END IF;
END;
$seed_post$;

COMMIT;
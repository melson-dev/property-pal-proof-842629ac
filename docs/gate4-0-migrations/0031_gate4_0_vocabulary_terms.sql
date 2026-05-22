-- Gate 4-0 — Generic vocabulary lookup table
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Scope:
--   * Single generic taxonomy table replacing five would-be enums
--     (property_type, room_count, purpose, building_age_bucket,
--     floor_preference).
--   * Category allow-list is CLOSED in Gate 4-0; adding a new
--     category is a future Gate 4-0.x migration, not a runtime admin
--     action.
--   * No hard delete; removal = deprecated_at = now().
--   * label_key is an i18n key, not a display string.
--
-- Out of scope:
--   * feature_tag (separate table, distinct lifecycle) -> 0033.
--   * RLS / grants -> 0035.
--   * Seed data -> follows 0034 manifest contract; not in this gate.

BEGIN;

CREATE TABLE public.vocabulary_terms (
  id            uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  category      text NOT NULL,
  slug          text NOT NULL,
  label_key     text NOT NULL,
  sort_order    int  NOT NULL DEFAULT 0,
  deprecated_at timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT vocabulary_terms_category_chk CHECK (category IN (
    'property_type',
    'room_count',
    'purpose',
    'building_age_bucket',
    'floor_preference'
  )),

  CONSTRAINT vocabulary_terms_slug_chk CHECK (
    slug ~ '^[a-z0-9][a-z0-9_]*$'
  ),

  CONSTRAINT vocabulary_terms_label_key_chk CHECK (
    label_key ~ '^[a-z][a-z0-9_.]*$'
  )
);

-- (category, slug) is the import / FK-by-slug key. Globally, slugs
-- may repeat across categories (e.g. 'other' under multiple categories).
CREATE UNIQUE INDEX vocabulary_terms_category_slug_uidx
  ON public.vocabulary_terms (category, slug);

-- Hot path for pickers: list active terms in a category, sorted.
CREATE INDEX vocabulary_terms_category_active_idx
  ON public.vocabulary_terms (category, sort_order)
  WHERE deprecated_at IS NULL;

-- Reuse Gate 1 updated_at trigger.
CREATE TRIGGER tg_vocabulary_terms_set_updated_at
  BEFORE UPDATE ON public.vocabulary_terms
  FOR EACH ROW
  EXECUTE FUNCTION private.tg_set_updated_at();

COMMIT;

-- Notes for 4A/4B consumers:
--   * Reference vocabulary_terms by id (uuid).
--   * Enforce category on the consumer side via a BEFORE INSERT/UPDATE
--     trigger that checks vocabulary_terms.category for the referenced id.
--     Example (4B): properties.property_type_term_id trigger asserts
--     category = 'property_type'.
--   * Pickers / UI must filter deprecated_at IS NULL. Historical rows on
--     consumer tables may still reference deprecated terms; that is by
--     design (no hard delete).

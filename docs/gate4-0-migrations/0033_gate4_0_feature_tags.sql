-- Gate 4-0 — feature_tag lookup table
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Scope:
--   * Single shared feature catalog used by both Talep (Gate 4A) and
--     Property (Gate 4B).
--   * Referenced by uuid id. slug is unique and indexed for stable
--     imports / deep links, but is NOT the primary FK reference.
--   * deprecated_at instead of deleted_at: feature tags are never
--     hard-deleted because historical consumer rows may still
--     reference them.
--
-- Out of scope:
--   * Seed data (see 0034 manifest contract).
--   * RLS / grants -> 0035.
--   * Talep/Property feature relations -> Gate 4A/4B (see r4 §11
--     Arrays warning -- join tables preferred over uuid[]).

BEGIN;

CREATE TABLE public.feature_tag (
  id            uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  slug          text NOT NULL,
  label_key     text NOT NULL,         -- i18n key, never a display string
  category      text NOT NULL,         -- e.g. 'amenity','view','heating','finish','building','location'
  sort_order    smallint NOT NULL DEFAULT 0,
  deprecated_at timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT feature_tag_slug_chk CHECK (slug ~ '^[a-z0-9][a-z0-9_]*$'),
  CONSTRAINT feature_tag_label_key_chk CHECK (label_key ~ '^[a-z][a-z0-9_.]*$'),
  CONSTRAINT feature_tag_category_chk  CHECK (category ~ '^[a-z][a-z0-9_]*$')
);

-- Globally unique slug (stable URLs, idempotent imports).
CREATE UNIQUE INDEX feature_tag_slug_uidx
  ON public.feature_tag (slug);

-- Hot path for pickers: list active tags in a category, sorted.
CREATE INDEX feature_tag_category_active_idx
  ON public.feature_tag (category, sort_order)
  WHERE deprecated_at IS NULL;

-- Reuse Gate 1 updated_at trigger.
CREATE TRIGGER tg_feature_tag_set_updated_at
  BEFORE UPDATE ON public.feature_tag
  FOR EACH ROW
  EXECUTE FUNCTION private.tg_set_updated_at();

COMMIT;

-- Notes:
--   * No hard delete. Removal = deprecated_at = now().
--   * 4A/4B feature relations must use join tables by default
--     (r4 §11). uuid[] is only acceptable with an explicit validation
--     trigger / RPC check; that decision lives in the 4A/4B PR, not
--     here.
--   * category is free-text (with a slug-shaped CHECK) rather than an
--     enum so admin RPCs can introduce a new feature category without
--     a migration. If a strict category enum is needed later, it can
--     be added by a follow-up migration without breaking existing rows.

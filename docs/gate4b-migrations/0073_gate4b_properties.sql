-- Gate 4B — public.properties core table
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Dependencies (must exist in dev before apply):
--   - public.op_type             (Gate 4-0 enum)
--   - public.currency_code       (Gate 4-0 enum)
--   - public.visibility          (Gate 4-0 enum: private|workspace)
--   - public.trash_reason        (Gate 3 enum; REUSED — no Gate-4B-specific enum)
--   - public.vocabulary_terms    (Gate 4-0)
--   - public.vocabulary_terms_category_chk includes 'property_status' (Gate 4B 0070)
--   - property_status seed rows (Gate 4B 0071)  — required by RPC default; not
--     directly enforced here
--   - public.contacts            (Gate 3)
--   - public.areas               (Gate 4-0)
--   - private.tg_set_updated_at()(Gate 1)
--   - extensions.gen_random_uuid()(Gate 1)
--
-- Out of scope (NOT created here):
--   property_feature_tag join, photos, AI/matching columns, multi-owner.

BEGIN;

CREATE TABLE public.properties (
  id                     uuid                 PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  workspace_id           uuid                 NOT NULL,
  owner_user_id          uuid                 NOT NULL,

  -- Optional contact (Mülk Sahibi). Same-workspace + not-trashed
  -- enforced by RPC; FK alone cannot express either constraint.
  owner_contact_id       uuid                 NULL,

  title                  text                 NOT NULL,
  op_type                public.op_type       NOT NULL,

  property_type_term_id  uuid                 NULL,
  currency_code          public.currency_code NOT NULL DEFAULT 'TRY',
  price                  numeric(14,2)        NULL,

  area_id                uuid                 NULL,
  address_text           text                 NULL,

  room_count_term_id     uuid                 NULL,
  building_age_term_id   uuid                 NULL,

  gross_sqm              numeric(10,2)        NULL,
  net_sqm                numeric(10,2)        NULL,

  floor                  integer              NULL,
  floor_label            text                 NULL,
  total_floors           integer              NULL,

  status_term_id         uuid                 NOT NULL,
  visibility             public.visibility    NOT NULL DEFAULT 'private',

  created_at             timestamptz          NOT NULL DEFAULT now(),
  updated_at             timestamptz          NOT NULL DEFAULT now(),
  created_by             uuid                 NOT NULL,
  updated_by             uuid                 NOT NULL,

  deleted_at             timestamptz          NULL,
  deleted_by             uuid                 NULL,
  purge_after            timestamptz          NULL,

  -- Title shape (non-empty after trim is enforced by trigger below;
  -- this CHECK only caps length defensively).
  CONSTRAINT properties_title_len_chk
    CHECK (length(title) BETWEEN 1 AND 200),

  CONSTRAINT properties_price_nonneg_chk
    CHECK (price IS NULL OR price >= 0),

  CONSTRAINT properties_gross_sqm_nonneg_chk
    CHECK (gross_sqm IS NULL OR gross_sqm >= 0),

  CONSTRAINT properties_net_sqm_nonneg_chk
    CHECK (net_sqm   IS NULL OR net_sqm   >= 0),

  CONSTRAINT properties_net_le_gross_chk
    CHECK (net_sqm IS NULL OR gross_sqm IS NULL OR net_sqm <= gross_sqm),

  CONSTRAINT properties_total_floors_nonneg_chk
    CHECK (total_floors IS NULL OR total_floors >= 0),

  -- Basement escape: when floor < 0 (e.g. -1 = bodrum) the upper-bound
  -- check is skipped. When floor >= 0 and total_floors is known,
  -- floor must not exceed total_floors.
  CONSTRAINT properties_floor_le_total_chk
    CHECK (
      floor IS NULL
      OR total_floors IS NULL
      OR floor < 0
      OR floor <= total_floors
    ),

  -- Defensive cap on floor_label (trimmed by trigger before this check).
  CONSTRAINT properties_floor_label_len_chk
    CHECK (floor_label IS NULL OR length(floor_label) <= 64),

  -- address_text: defensive cap only (1KB). Privacy enforced server-side
  -- (never echoed into app_events metadata).
  CONSTRAINT properties_address_text_len_chk
    CHECK (address_text IS NULL OR length(address_text) <= 1024)
);

-- Foreign keys.
ALTER TABLE public.properties
  ADD CONSTRAINT properties_owner_contact_fk
    FOREIGN KEY (owner_contact_id) REFERENCES public.contacts(id) ON DELETE RESTRICT,
  ADD CONSTRAINT properties_property_type_term_fk
    FOREIGN KEY (property_type_term_id) REFERENCES public.vocabulary_terms(id),
  ADD CONSTRAINT properties_room_count_term_fk
    FOREIGN KEY (room_count_term_id) REFERENCES public.vocabulary_terms(id),
  ADD CONSTRAINT properties_building_age_term_fk
    FOREIGN KEY (building_age_term_id) REFERENCES public.vocabulary_terms(id),
  ADD CONSTRAINT properties_status_term_fk
    FOREIGN KEY (status_term_id) REFERENCES public.vocabulary_terms(id),
  ADD CONSTRAINT properties_area_fk
    FOREIGN KEY (area_id) REFERENCES public.areas(id) ON DELETE RESTRICT;

-- ---------------------------------------------------------------------------
-- Indexes (locked set from docs/gate4b-sql-plan/README.md §5.6)
-- ---------------------------------------------------------------------------

-- (a) Primary default_list hot path: workspace-scoped active rows,
-- newest-first, stable tiebreak.
CREATE INDEX IF NOT EXISTS properties_workspace_active_created_idx
  ON public.properties (workspace_id, created_at DESC, id DESC)
  WHERE deleted_at IS NULL;

-- (b) Composite for status-filtered list (user decision).
CREATE INDEX IF NOT EXISTS properties_workspace_status_active_idx
  ON public.properties (workspace_id, status_term_id)
  WHERE deleted_at IS NULL;

-- (c) Supports RLS private branch (owner_user_id = auth.uid()) and
-- "my properties" filters.
CREATE INDEX IF NOT EXISTS properties_workspace_owner_active_idx
  ON public.properties (workspace_id, owner_user_id)
  WHERE deleted_at IS NULL;

-- (d) Future area filters; partial because area_id is nullable.
CREATE INDEX IF NOT EXISTS properties_workspace_area_active_idx
  ON public.properties (workspace_id, area_id)
  WHERE deleted_at IS NULL AND area_id IS NOT NULL;

-- (e) Reverse lookup from contact detail; partial because FK nullable.
CREATE INDEX IF NOT EXISTS properties_owner_contact_active_idx
  ON public.properties (owner_contact_id)
  WHERE deleted_at IS NULL AND owner_contact_id IS NOT NULL;

-- (f) Trash views; mirrors Gate 3 contacts pattern.
CREATE INDEX IF NOT EXISTS properties_workspace_trash_idx
  ON public.properties (workspace_id, deleted_at);

-- (g) Purge worker.
CREATE INDEX IF NOT EXISTS properties_purge_after_trashed_idx
  ON public.properties (purge_after)
  WHERE deleted_at IS NOT NULL;

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------

-- updated_at via existing Gate 1 helper.
CREATE TRIGGER tg_properties_set_updated_at
  BEFORE UPDATE ON public.properties
  FOR EACH ROW
  EXECUTE FUNCTION private.tg_set_updated_at();

-- Normalize free-form text fields BEFORE validation:
--   - trim/null-empty title (NOT NULL enforced by column + post-trim check)
--   - trim/null-empty floor_label
--   - trim/null-empty address_text
CREATE OR REPLACE FUNCTION public.tg_properties_normalize_text()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  NEW.title       := btrim(NEW.title);
  NEW.floor_label := nullif(btrim(NEW.floor_label), '');
  NEW.address_text:= nullif(btrim(NEW.address_text), '');

  IF NEW.title IS NULL OR length(NEW.title) = 0 THEN
    RAISE EXCEPTION 'properties: title is required'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_properties_normalize_text() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER tg_properties_normalize_text_biu
  BEFORE INSERT OR UPDATE ON public.properties
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_properties_normalize_text();

-- Validate term-id columns reference vocabulary_terms rows of the
-- correct category. Deprecated terms may only be re-assigned to the
-- same already-stored term_id (i.e. NEW = OLD); a NEW assignment of a
-- deprecated term is rejected. status_term_id is NOT NULL; the other
-- three are nullable.
CREATE OR REPLACE FUNCTION public.tg_properties_validate_terms()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_category   text;
  v_deprecated timestamptz;
BEGIN
  -- status_term_id (required, category = 'property_status')
  IF NEW.status_term_id IS NULL THEN
    RAISE EXCEPTION 'properties: status_term_id is required'
      USING ERRCODE = 'not_null_violation';
  END IF;
  SELECT vt.category, vt.deprecated_at INTO v_category, v_deprecated
    FROM public.vocabulary_terms vt WHERE vt.id = NEW.status_term_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'properties: status_term_id % not found', NEW.status_term_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_category <> 'property_status' THEN
    RAISE EXCEPTION 'properties: status_term_id must reference category=property_status (got %)', v_category
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_deprecated IS NOT NULL AND (TG_OP = 'INSERT'
       OR NEW.status_term_id IS DISTINCT FROM OLD.status_term_id) THEN
    RAISE EXCEPTION 'properties: cannot assign deprecated status term %', NEW.status_term_id
      USING ERRCODE = 'check_violation';
  END IF;

  -- property_type_term_id (optional, category = 'property_type')
  IF NEW.property_type_term_id IS NOT NULL THEN
    SELECT vt.category, vt.deprecated_at INTO v_category, v_deprecated
      FROM public.vocabulary_terms vt WHERE vt.id = NEW.property_type_term_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'properties: property_type_term_id % not found', NEW.property_type_term_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_category <> 'property_type' THEN
      RAISE EXCEPTION 'properties: property_type_term_id must reference category=property_type (got %)', v_category
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_deprecated IS NOT NULL AND (TG_OP = 'INSERT'
         OR NEW.property_type_term_id IS DISTINCT FROM OLD.property_type_term_id) THEN
      RAISE EXCEPTION 'properties: cannot assign deprecated property_type term %', NEW.property_type_term_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- room_count_term_id (optional, category = 'room_count')
  IF NEW.room_count_term_id IS NOT NULL THEN
    SELECT vt.category, vt.deprecated_at INTO v_category, v_deprecated
      FROM public.vocabulary_terms vt WHERE vt.id = NEW.room_count_term_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'properties: room_count_term_id % not found', NEW.room_count_term_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_category <> 'room_count' THEN
      RAISE EXCEPTION 'properties: room_count_term_id must reference category=room_count (got %)', v_category
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_deprecated IS NOT NULL AND (TG_OP = 'INSERT'
         OR NEW.room_count_term_id IS DISTINCT FROM OLD.room_count_term_id) THEN
      RAISE EXCEPTION 'properties: cannot assign deprecated room_count term %', NEW.room_count_term_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- building_age_term_id (optional, category = 'building_age_bucket')
  IF NEW.building_age_term_id IS NOT NULL THEN
    SELECT vt.category, vt.deprecated_at INTO v_category, v_deprecated
      FROM public.vocabulary_terms vt WHERE vt.id = NEW.building_age_term_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'properties: building_age_term_id % not found', NEW.building_age_term_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_category <> 'building_age_bucket' THEN
      RAISE EXCEPTION 'properties: building_age_term_id must reference category=building_age_bucket (got %)', v_category
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_deprecated IS NOT NULL AND (TG_OP = 'INSERT'
         OR NEW.building_age_term_id IS DISTINCT FROM OLD.building_age_term_id) THEN
      RAISE EXCEPTION 'properties: cannot assign deprecated building_age term %', NEW.building_age_term_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_properties_validate_terms() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER tg_properties_validate_terms_biu
  BEFORE INSERT OR UPDATE OF status_term_id,
                              property_type_term_id,
                              room_count_term_id,
                              building_age_term_id
  ON public.properties
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_properties_validate_terms();

-- Enable RLS (policies + grants in 0074).
ALTER TABLE public.properties ENABLE ROW LEVEL SECURITY;

COMMIT;

-- End of Gate 4B properties table (review-only).
-- No RLS policies. No grants. No RPCs. No seed data. No app_events.

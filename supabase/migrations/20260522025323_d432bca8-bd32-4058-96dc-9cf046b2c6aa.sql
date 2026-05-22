-- Gate 4-0 — Shared vocabulary & areas hierarchy (no Talep, no Properties, no app_events, no seed)

-- ============================================================
-- 0030 — Hard control/protocol enums
-- ============================================================
BEGIN;
CREATE TYPE public.op_type AS ENUM ('sale', 'rent');
CREATE TYPE public.visibility AS ENUM ('private', 'workspace');
CREATE TYPE public.area_level AS ENUM ('country', 'province', 'district');
CREATE TYPE public.currency_code AS ENUM ('TRY', 'USD', 'EUR', 'GBP');
COMMIT;

-- ============================================================
-- 0031 — Generic vocabulary lookup table
-- ============================================================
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
    'property_type','room_count','purpose','building_age_bucket','floor_preference'
  )),
  CONSTRAINT vocabulary_terms_slug_chk CHECK (slug ~ '^[a-z0-9][a-z0-9_]*$'),
  CONSTRAINT vocabulary_terms_label_key_chk CHECK (label_key ~ '^[a-z][a-z0-9_.]*$')
);
CREATE UNIQUE INDEX vocabulary_terms_category_slug_uidx
  ON public.vocabulary_terms (category, slug);
CREATE INDEX vocabulary_terms_category_active_idx
  ON public.vocabulary_terms (category, sort_order)
  WHERE deprecated_at IS NULL;
CREATE TRIGGER tg_vocabulary_terms_set_updated_at
  BEFORE UPDATE ON public.vocabulary_terms
  FOR EACH ROW EXECUTE FUNCTION private.tg_set_updated_at();
COMMIT;

-- ============================================================
-- 0032 — Hierarchical areas table + invariants trigger
-- ============================================================
BEGIN;
CREATE TABLE public.areas (
  id             uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  parent_id      uuid REFERENCES public.areas(id) ON DELETE RESTRICT,
  level          public.area_level NOT NULL,
  name           text NOT NULL,
  slug           text NOT NULL,
  code           text,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  deleted_at     timestamptz,
  deleted_reason text,
  CONSTRAINT areas_slug_chk CHECK (slug ~ '^[a-z0-9][a-z0-9_-]*$'),
  CONSTRAINT areas_name_len_chk           CHECK (char_length(name) BETWEEN 1 AND 160),
  CONSTRAINT areas_code_len_chk           CHECK (code IS NULL OR char_length(code) <= 32),
  CONSTRAINT areas_deleted_reason_len_chk CHECK (deleted_reason IS NULL OR char_length(deleted_reason) <= 200)
);
CREATE UNIQUE INDEX areas_root_level_slug_uidx
  ON public.areas (level, slug)
  WHERE parent_id IS NULL AND deleted_at IS NULL;
CREATE UNIQUE INDEX areas_child_parent_level_slug_uidx
  ON public.areas (parent_id, level, slug)
  WHERE parent_id IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX areas_parent_idx ON public.areas (parent_id) WHERE deleted_at IS NULL;
CREATE INDEX areas_level_idx  ON public.areas (level)     WHERE deleted_at IS NULL;

CREATE TRIGGER tg_areas_set_updated_at
  BEFORE UPDATE ON public.areas
  FOR EACH ROW EXECUTE FUNCTION private.tg_set_updated_at();

CREATE OR REPLACE FUNCTION public.tg_areas_enforce_hierarchy()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_parent      public.areas%ROWTYPE;
  v_walk_id     uuid;
  v_walk_steps  int := 0;
  v_active_kids int;
BEGIN
  IF NEW.level = 'country' THEN
    IF NEW.parent_id IS NOT NULL THEN
      RAISE EXCEPTION 'areas: country rows must have parent_id IS NULL'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF NEW.parent_id IS NULL THEN
      RAISE EXCEPTION 'areas: % rows require a parent', NEW.level
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT * INTO v_parent FROM public.areas WHERE id = NEW.parent_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'areas: parent_id % not found', NEW.parent_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.level = 'province' AND v_parent.level <> 'country' THEN
      RAISE EXCEPTION 'areas: province parent must be country (got %)', v_parent.level
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.level = 'district' AND v_parent.level <> 'province' THEN
      RAISE EXCEPTION 'areas: district parent must be province (got %)', v_parent.level
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.deleted_at IS NULL AND v_parent.deleted_at IS NOT NULL THEN
      RAISE EXCEPTION 'areas: active child requires active parent (parent % is soft-deleted)', v_parent.id
        USING ERRCODE = 'check_violation';
    END IF;

    -- Rule 5: cycle guard. Walk parent chain; bail if we revisit NEW.id.
    v_walk_id := v_parent.id;
    WHILE v_walk_id IS NOT NULL AND v_walk_steps < 16 LOOP
      IF v_walk_id = NEW.id THEN
        RAISE EXCEPTION 'areas: cycle detected via parent_id %', NEW.parent_id
          USING ERRCODE = 'check_violation';
      END IF;
      SELECT parent_id INTO v_walk_id FROM public.areas WHERE id = v_walk_id;
      v_walk_steps := v_walk_steps + 1;
    END LOOP;
  END IF;

  IF TG_OP = 'UPDATE'
     AND OLD.deleted_at IS NULL
     AND NEW.deleted_at IS NOT NULL THEN
    SELECT COUNT(*) INTO v_active_kids
      FROM public.areas
      WHERE parent_id = NEW.id AND deleted_at IS NULL;
    IF v_active_kids > 0 THEN
      RAISE EXCEPTION 'areas: cannot soft-delete % while % active children exist',
                      NEW.id, v_active_kids
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.tg_areas_enforce_hierarchy()
  FROM public, anon, authenticated;

CREATE TRIGGER tg_areas_enforce_hierarchy
  BEFORE INSERT OR UPDATE ON public.areas
  FOR EACH ROW EXECUTE FUNCTION public.tg_areas_enforce_hierarchy();
COMMIT;

-- ============================================================
-- 0033 — feature_tag catalog
-- ============================================================
BEGIN;
CREATE TABLE public.feature_tag (
  id            uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  slug          text NOT NULL,
  label_key     text NOT NULL,
  category      text NOT NULL,
  sort_order    smallint NOT NULL DEFAULT 0,
  deprecated_at timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT feature_tag_slug_chk      CHECK (slug ~ '^[a-z0-9][a-z0-9_]*$'),
  CONSTRAINT feature_tag_label_key_chk CHECK (label_key ~ '^[a-z][a-z0-9_.]*$'),
  CONSTRAINT feature_tag_category_chk  CHECK (category ~ '^[a-z][a-z0-9_]*$')
);
CREATE UNIQUE INDEX feature_tag_slug_uidx
  ON public.feature_tag (slug);
CREATE INDEX feature_tag_category_active_idx
  ON public.feature_tag (category, sort_order)
  WHERE deprecated_at IS NULL;
CREATE TRIGGER tg_feature_tag_set_updated_at
  BEFORE UPDATE ON public.feature_tag
  FOR EACH ROW EXECUTE FUNCTION private.tg_set_updated_at();
COMMIT;

-- ============================================================
-- 0035 — RLS + grants for the three vocabulary tables
-- ============================================================
BEGIN;
ALTER TABLE public.areas             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vocabulary_terms  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.feature_tag       ENABLE ROW LEVEL SECURITY;

CREATE POLICY areas_read_authenticated
  ON public.areas FOR SELECT TO authenticated
  USING (deleted_at IS NULL);

CREATE POLICY vocabulary_terms_read_authenticated
  ON public.vocabulary_terms FOR SELECT TO authenticated
  USING (deprecated_at IS NULL);

CREATE POLICY feature_tag_read_authenticated
  ON public.feature_tag FOR SELECT TO authenticated
  USING (deprecated_at IS NULL);

GRANT SELECT ON public.areas             TO authenticated;
GRANT SELECT ON public.vocabulary_terms  TO authenticated;
GRANT SELECT ON public.feature_tag       TO authenticated;

REVOKE ALL ON public.areas             FROM anon;
REVOKE ALL ON public.vocabulary_terms  FROM anon;
REVOKE ALL ON public.feature_tag       FROM anon;

REVOKE INSERT, UPDATE, DELETE ON public.areas
  FROM public, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.vocabulary_terms
  FROM public, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.feature_tag
  FROM public, anon, authenticated;
COMMIT;
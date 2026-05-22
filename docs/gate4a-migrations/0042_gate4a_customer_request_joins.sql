-- Gate 4A — customer_request_* join tables (no uuid[] arrays)
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Pattern:
--   - Composite PK on (request_id, <target_id>).
--   - FK to public.customer_requests(id) ON DELETE CASCADE so hard-delete
--     of a request (only via service-role purge) drops its prefs.
--   - FK to lookup table (areas, vocabulary_terms, feature_tag).
--   - For vocabulary_terms targets, a per-table BEFORE INSERT/UPDATE trigger
--     enforces the category match and rejects deprecated/soft-deleted refs.
--   - For areas/feature_tag, a per-table trigger rejects soft-deleted refs.
--   - Defense-in-depth backstop for preferred/excluded overlap: a deferred
--     trigger on each "preferred" table checks that no row in the matching
--     "excluded" table shares the same (request_id, target_id), and vice
--     versa. RPC layer also enforces this (primary gate).
--
-- All tables: RLS enabled here, policies defined in 0043.

BEGIN;

-------------------------------------------------------------------------------
-- AREAS
-------------------------------------------------------------------------------
CREATE TABLE public.customer_request_areas_preferred (
  request_id uuid     NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  area_id    uuid     NOT NULL REFERENCES public.areas(id),
  weight     smallint NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, area_id)
);

CREATE TABLE public.customer_request_areas_excluded (
  request_id uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  area_id    uuid NOT NULL REFERENCES public.areas(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, area_id)
);

CREATE INDEX idx_crap_area ON public.customer_request_areas_preferred(area_id);
CREATE INDEX idx_crae_area ON public.customer_request_areas_excluded(area_id);

-------------------------------------------------------------------------------
-- VOCABULARY-BACKED PREFERENCE TABLES
-- Each has a (request_id, term_id) PK and is constrained by a per-table
-- trigger to a single vocabulary_terms.category.
-------------------------------------------------------------------------------
CREATE TABLE public.customer_request_property_types (
  request_id uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  term_id    uuid NOT NULL REFERENCES public.vocabulary_terms(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, term_id)
);

CREATE TABLE public.customer_request_room_counts (
  request_id uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  term_id    uuid NOT NULL REFERENCES public.vocabulary_terms(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, term_id)
);

CREATE TABLE public.customer_request_purposes (
  request_id uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  term_id    uuid NOT NULL REFERENCES public.vocabulary_terms(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, term_id)
);

CREATE TABLE public.customer_request_building_age_prefs (
  request_id uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  term_id    uuid NOT NULL REFERENCES public.vocabulary_terms(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, term_id)
);

CREATE TABLE public.customer_request_floor_prefs (
  request_id uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  term_id    uuid NOT NULL REFERENCES public.vocabulary_terms(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, term_id)
);

-------------------------------------------------------------------------------
-- FEATURE TAGS
-------------------------------------------------------------------------------
CREATE TABLE public.customer_request_features_required (
  request_id     uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  feature_tag_id uuid NOT NULL REFERENCES public.feature_tag(id),
  created_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, feature_tag_id)
);

CREATE TABLE public.customer_request_features_excluded (
  request_id     uuid NOT NULL REFERENCES public.customer_requests(id) ON DELETE CASCADE,
  feature_tag_id uuid NOT NULL REFERENCES public.feature_tag(id),
  created_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, feature_tag_id)
);

CREATE INDEX idx_crfr_tag ON public.customer_request_features_required(feature_tag_id);
CREATE INDEX idx_crfe_tag ON public.customer_request_features_excluded(feature_tag_id);

-------------------------------------------------------------------------------
-- VALIDATION TRIGGERS
-------------------------------------------------------------------------------

-- Generic vocab category + active check
CREATE OR REPLACE FUNCTION public.tg_cr_join_validate_vocab()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_required_category text := TG_ARGV[0];
  v_category   text;
  v_deprecated timestamptz;
BEGIN
  SELECT vt.category, vt.deprecated_at
    INTO v_category, v_deprecated
    FROM public.vocabulary_terms vt
   WHERE vt.id = NEW.term_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION '%: term_id % not found', TG_TABLE_NAME, NEW.term_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_category <> v_required_category THEN
    RAISE EXCEPTION '%: term_id % must be category=% (got %)',
      TG_TABLE_NAME, NEW.term_id, v_required_category, v_category
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_deprecated IS NOT NULL THEN
    RAISE EXCEPTION '%: cannot reference deprecated term %', TG_TABLE_NAME, NEW.term_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_cr_join_validate_vocab() FROM PUBLIC, anon, authenticated;

-- Area active check
CREATE OR REPLACE FUNCTION public.tg_cr_join_validate_area()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE v_deleted timestamptz;
BEGIN
  SELECT a.deleted_at INTO v_deleted FROM public.areas a WHERE a.id = NEW.area_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION '%: area_id % not found', TG_TABLE_NAME, NEW.area_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_deleted IS NOT NULL THEN
    RAISE EXCEPTION '%: cannot reference soft-deleted area %', TG_TABLE_NAME, NEW.area_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_cr_join_validate_area() FROM PUBLIC, anon, authenticated;

-- Feature_tag active check
CREATE OR REPLACE FUNCTION public.tg_cr_join_validate_feature_tag()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE v_deprecated timestamptz;
BEGIN
  SELECT f.deprecated_at INTO v_deprecated FROM public.feature_tag f WHERE f.id = NEW.feature_tag_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION '%: feature_tag_id % not found', TG_TABLE_NAME, NEW.feature_tag_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_deprecated IS NOT NULL THEN
    RAISE EXCEPTION '%: cannot reference deprecated feature_tag %', TG_TABLE_NAME, NEW.feature_tag_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_cr_join_validate_feature_tag() FROM PUBLIC, anon, authenticated;

-- Overlap backstop (areas)
CREATE OR REPLACE FUNCTION public.tg_cr_areas_overlap_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_TABLE_NAME = 'customer_request_areas_preferred' THEN
    IF EXISTS (SELECT 1 FROM public.customer_request_areas_excluded x
                WHERE x.request_id = NEW.request_id AND x.area_id = NEW.area_id) THEN
      RAISE EXCEPTION 'customer_request_areas: area % is in excluded set for request %', NEW.area_id, NEW.request_id
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF EXISTS (SELECT 1 FROM public.customer_request_areas_preferred p
                WHERE p.request_id = NEW.request_id AND p.area_id = NEW.area_id) THEN
      RAISE EXCEPTION 'customer_request_areas: area % is in preferred set for request %', NEW.area_id, NEW.request_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_cr_areas_overlap_guard() FROM PUBLIC, anon, authenticated;

-- Overlap backstop (features)
CREATE OR REPLACE FUNCTION public.tg_cr_features_overlap_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_TABLE_NAME = 'customer_request_features_required' THEN
    IF EXISTS (SELECT 1 FROM public.customer_request_features_excluded x
                WHERE x.request_id = NEW.request_id AND x.feature_tag_id = NEW.feature_tag_id) THEN
      RAISE EXCEPTION 'customer_request_features: feature % is in excluded set for request %', NEW.feature_tag_id, NEW.request_id
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF EXISTS (SELECT 1 FROM public.customer_request_features_required p
                WHERE p.request_id = NEW.request_id AND p.feature_tag_id = NEW.feature_tag_id) THEN
      RAISE EXCEPTION 'customer_request_features: feature % is in required set for request %', NEW.feature_tag_id, NEW.request_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_cr_features_overlap_guard() FROM PUBLIC, anon, authenticated;

-------------------------------------------------------------------------------
-- WIRE TRIGGERS
-------------------------------------------------------------------------------
-- Areas: active + overlap
CREATE TRIGGER tg_crap_validate_area BEFORE INSERT OR UPDATE OF area_id
  ON public.customer_request_areas_preferred
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_area();
CREATE TRIGGER tg_crap_overlap BEFORE INSERT OR UPDATE
  ON public.customer_request_areas_preferred
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_areas_overlap_guard();

CREATE TRIGGER tg_crae_validate_area BEFORE INSERT OR UPDATE OF area_id
  ON public.customer_request_areas_excluded
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_area();
CREATE TRIGGER tg_crae_overlap BEFORE INSERT OR UPDATE
  ON public.customer_request_areas_excluded
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_areas_overlap_guard();

-- Vocabulary-backed prefs: category-locked
CREATE TRIGGER tg_crpt_validate_vocab BEFORE INSERT OR UPDATE OF term_id
  ON public.customer_request_property_types
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_vocab('property_type');

CREATE TRIGGER tg_crrc_validate_vocab BEFORE INSERT OR UPDATE OF term_id
  ON public.customer_request_room_counts
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_vocab('room_count');

CREATE TRIGGER tg_crpu_validate_vocab BEFORE INSERT OR UPDATE OF term_id
  ON public.customer_request_purposes
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_vocab('purpose');

CREATE TRIGGER tg_crba_validate_vocab BEFORE INSERT OR UPDATE OF term_id
  ON public.customer_request_building_age_prefs
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_vocab('building_age_bucket');

CREATE TRIGGER tg_crfl_validate_vocab BEFORE INSERT OR UPDATE OF term_id
  ON public.customer_request_floor_prefs
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_vocab('floor_preference');

-- Features: active + overlap
CREATE TRIGGER tg_crfr_validate_tag BEFORE INSERT OR UPDATE OF feature_tag_id
  ON public.customer_request_features_required
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_feature_tag();
CREATE TRIGGER tg_crfr_overlap BEFORE INSERT OR UPDATE
  ON public.customer_request_features_required
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_features_overlap_guard();

CREATE TRIGGER tg_crfe_validate_tag BEFORE INSERT OR UPDATE OF feature_tag_id
  ON public.customer_request_features_excluded
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_join_validate_feature_tag();
CREATE TRIGGER tg_crfe_overlap BEFORE INSERT OR UPDATE
  ON public.customer_request_features_excluded
  FOR EACH ROW EXECUTE FUNCTION public.tg_cr_features_overlap_guard();

-- Enable RLS on all join tables (policies live in 0043)
ALTER TABLE public.customer_request_areas_preferred     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_areas_excluded      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_property_types      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_room_counts         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_purposes            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_building_age_prefs  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_floor_prefs         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_features_required   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_features_excluded   ENABLE ROW LEVEL SECURITY;

COMMIT;

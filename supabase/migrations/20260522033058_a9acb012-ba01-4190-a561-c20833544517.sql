-- Gate 4A schema-only apply: 0040 + 0041 + 0042 + 0043
-- Source of truth: docs/gate4a-migrations/0040..0043 (review-only docs)

-- =====================================================================
-- 0040 — Pre-migration: extend vocabulary_terms_category_chk
-- =====================================================================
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

  FOREACH v_cat IN ARRAY v_required LOOP
    IF position(quote_literal(v_cat) IN v_def) = 0 THEN
      v_missing := v_missing || v_cat;
    END IF;
  END LOOP;

  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4a.vocab_category_check_drift: existing CHECK is missing required Gate 4-0 categories: %; def=%',
      v_missing, v_def;
  END IF;

  IF position(quote_literal('customer_request_status') IN v_def) > 0 THEN
    RAISE EXCEPTION 'gate4a.vocab_category_check_drift: customer_request_status is already present in vocabulary_terms_category_chk; def=%', v_def;
  END IF;
END
$gate4a_premig$;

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

-- =====================================================================
-- 0041 — customer_requests core table
-- =====================================================================
CREATE TABLE public.customer_requests (
  id                uuid        PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  workspace_id      uuid        NOT NULL,
  owner_user_id     uuid        NOT NULL,
  visibility        public.visibility NOT NULL DEFAULT 'private',
  customer_id       uuid        NOT NULL,
  op_type           public.op_type        NOT NULL,
  currency_code     public.currency_code  NOT NULL,
  budget_min        numeric(14,2),
  budget_max        numeric(14,2),
  min_gross_sqm     integer,
  max_gross_sqm     integer,
  status_term_id    uuid        NOT NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  created_by        uuid        NOT NULL,
  updated_by        uuid        NOT NULL,
  deleted_at        timestamptz,
  deleted_by        uuid,
  purge_after       timestamptz,
  CONSTRAINT customer_requests_budget_order_chk
    CHECK (budget_min IS NULL OR budget_max IS NULL OR budget_min <= budget_max),
  CONSTRAINT customer_requests_sqm_order_chk
    CHECK (min_gross_sqm IS NULL OR max_gross_sqm IS NULL OR min_gross_sqm <= max_gross_sqm),
  CONSTRAINT customer_requests_budget_nonneg_chk
    CHECK ((budget_min IS NULL OR budget_min >= 0)
       AND (budget_max IS NULL OR budget_max >= 0)),
  CONSTRAINT customer_requests_sqm_nonneg_chk
    CHECK ((min_gross_sqm IS NULL OR min_gross_sqm >= 0)
       AND (max_gross_sqm IS NULL OR max_gross_sqm >= 0))
);

ALTER TABLE public.customer_requests
  ADD CONSTRAINT customer_requests_customer_fk
    FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE RESTRICT,
  ADD CONSTRAINT customer_requests_status_term_fk
    FOREIGN KEY (status_term_id) REFERENCES public.vocabulary_terms(id);

CREATE INDEX idx_cr_workspace        ON public.customer_requests(workspace_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_owner            ON public.customer_requests(owner_user_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_customer         ON public.customer_requests(customer_id)  WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_status_term      ON public.customer_requests(status_term_id);
CREATE INDEX idx_cr_visibility       ON public.customer_requests(workspace_id, visibility) WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_purge_after      ON public.customer_requests(purge_after) WHERE purge_after IS NOT NULL;

CREATE TRIGGER tg_customer_requests_set_updated_at
  BEFORE UPDATE ON public.customer_requests
  FOR EACH ROW
  EXECUTE FUNCTION private.tg_set_updated_at();

CREATE OR REPLACE FUNCTION public.tg_customer_requests_validate_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_category   text;
  v_deprecated timestamptz;
BEGIN
  IF NEW.status_term_id IS NULL THEN
    RAISE EXCEPTION 'customer_requests: status_term_id is required'
      USING ERRCODE = 'not_null_violation';
  END IF;

  SELECT vt.category, vt.deprecated_at
    INTO v_category, v_deprecated
    FROM public.vocabulary_terms vt
   WHERE vt.id = NEW.status_term_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'customer_requests: status_term_id % not found in vocabulary_terms', NEW.status_term_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  IF v_category <> 'customer_request_status' THEN
    RAISE EXCEPTION 'customer_requests: status_term_id must reference category=customer_request_status (got %)', v_category
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_deprecated IS NOT NULL THEN
    IF TG_OP = 'INSERT'
       OR (TG_OP = 'UPDATE' AND NEW.status_term_id IS DISTINCT FROM OLD.status_term_id) THEN
      RAISE EXCEPTION 'customer_requests: cannot assign deprecated status term %', NEW.status_term_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.tg_customer_requests_validate_status() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER tg_customer_requests_validate_status_biu
  BEFORE INSERT OR UPDATE OF status_term_id ON public.customer_requests
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_customer_requests_validate_status();

ALTER TABLE public.customer_requests ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- 0042 — join tables, validation triggers, overlap guards
-- =====================================================================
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

-- Validation trigger functions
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

-- Wire triggers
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

ALTER TABLE public.customer_request_areas_preferred     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_areas_excluded      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_property_types      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_room_counts         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_purposes            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_building_age_prefs  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_floor_prefs         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_features_required   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_request_features_excluded   ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- 0043 — RLS policies and grants
-- =====================================================================
CREATE POLICY customer_requests_select_owner_private
  ON public.customer_requests
  FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND visibility = 'private'
    AND owner_user_id = auth.uid()
    AND public.current_user_is_workspace_member(workspace_id)
  );

CREATE POLICY customer_requests_select_workspace_visible
  ON public.customer_requests
  FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND visibility = 'workspace'
    AND public.current_user_is_workspace_member(workspace_id)
  );

GRANT  SELECT                         ON public.customer_requests TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_requests FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_requests FROM anon;

CREATE POLICY crap_select_mirror
  ON public.customer_request_areas_preferred
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_areas_preferred.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_areas_preferred TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_areas_preferred FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_areas_preferred FROM anon;

CREATE POLICY crae_select_mirror
  ON public.customer_request_areas_excluded
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_areas_excluded.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_areas_excluded TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_areas_excluded FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_areas_excluded FROM anon;

CREATE POLICY crpt_select_mirror
  ON public.customer_request_property_types
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_property_types.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_property_types TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_property_types FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_property_types FROM anon;

CREATE POLICY crrc_select_mirror
  ON public.customer_request_room_counts
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_room_counts.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_room_counts TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_room_counts FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_room_counts FROM anon;

CREATE POLICY crpu_select_mirror
  ON public.customer_request_purposes
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_purposes.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_purposes TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_purposes FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_purposes FROM anon;

CREATE POLICY crba_select_mirror
  ON public.customer_request_building_age_prefs
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_building_age_prefs.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_building_age_prefs TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_building_age_prefs FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_building_age_prefs FROM anon;

CREATE POLICY crfl_select_mirror
  ON public.customer_request_floor_prefs
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_floor_prefs.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_floor_prefs TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_floor_prefs FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_floor_prefs FROM anon;

CREATE POLICY crfr_select_mirror
  ON public.customer_request_features_required
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_features_required.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_features_required TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_features_required FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_features_required FROM anon;

CREATE POLICY crfe_select_mirror
  ON public.customer_request_features_excluded
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_features_excluded.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_features_excluded TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_features_excluded FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_features_excluded FROM anon;
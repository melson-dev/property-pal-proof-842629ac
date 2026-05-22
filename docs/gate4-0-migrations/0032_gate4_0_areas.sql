-- Gate 4-0 — Hierarchical areas table
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Scope:
--   * Mutable hierarchical lookup: country -> province -> district.
--   * Two partial unique indexes (root vs child) to correctly handle
--     NULL parent_id without coalesce sentinels.
--   * BEFORE INSERT/UPDATE trigger enforcing the hierarchy invariants
--     (rules 1-7) -- CHECK is illegal because parent lookup is not
--     immutable.
--   * Soft delete only (deleted_at, deleted_reason). Never hard delete.
--
-- Out of scope:
--   * 'neighborhood' / 'mahalle' level (not in area_level enum in v1).
--   * Map / lat-lng / PostGIS.
--   * Seed data (see 0034 manifest contract).
--   * RLS / grants -> 0035.

BEGIN;

CREATE TABLE public.areas (
  id             uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  parent_id      uuid REFERENCES public.areas(id) ON DELETE RESTRICT,
  level          public.area_level NOT NULL,
  name           text NOT NULL,
  slug           text NOT NULL,
  code           text,                  -- e.g. TR province plate code, nullable elsewhere
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  deleted_at     timestamptz,
  deleted_reason text,

  CONSTRAINT areas_slug_chk CHECK (slug ~ '^[a-z0-9][a-z0-9_-]*$'),

  -- Hygiene length CHECKs (immutable string-shape only, not row-shape):
  --   * name           1..160  -- covers all real-world TR district/province names with margin
  --   * code           <= 32   -- TR plate codes are 2 chars; 32 leaves room for future ISO-style codes
  --   * deleted_reason <= 200  -- matches Gate 3 trash-reason convention
  CONSTRAINT areas_name_len_chk           CHECK (char_length(name) BETWEEN 1 AND 160),
  CONSTRAINT areas_code_len_chk           CHECK (code IS NULL OR char_length(code) <= 32),
  CONSTRAINT areas_deleted_reason_len_chk CHECK (deleted_reason IS NULL OR char_length(deleted_reason) <= 200)
);

-- Root rows: parent_id IS NULL. Uniqueness on (level, slug).
CREATE UNIQUE INDEX areas_root_level_slug_uidx
  ON public.areas (level, slug)
  WHERE parent_id IS NULL AND deleted_at IS NULL;

-- Child rows: parent_id IS NOT NULL. Uniqueness on (parent_id, level, slug).
CREATE UNIQUE INDEX areas_child_parent_level_slug_uidx
  ON public.areas (parent_id, level, slug)
  WHERE parent_id IS NOT NULL AND deleted_at IS NULL;

CREATE INDEX areas_parent_idx ON public.areas (parent_id) WHERE deleted_at IS NULL;
CREATE INDEX areas_level_idx  ON public.areas (level)     WHERE deleted_at IS NULL;

-- Reuse Gate 1 updated_at trigger.
CREATE TRIGGER tg_areas_set_updated_at
  BEFORE UPDATE ON public.areas
  FOR EACH ROW
  EXECUTE FUNCTION private.tg_set_updated_at();

-- ---------------------------------------------------------------------------
-- Hierarchy invariants trigger
-- ---------------------------------------------------------------------------
-- Enforces (also asserted by 0036 tests V-12..V-16):
--   1. country  => parent_id IS NULL
--   2. province => parent.level = 'country',  parent.deleted_at IS NULL
--   3. district => parent.level = 'province', parent.deleted_at IS NULL
--   4. neighborhood is not a legal level (enum guard + defense-in-depth)
--   5. no cycles (a row cannot be its own ancestor)
--   6. active child requires active parent
--   7. cannot soft-delete a parent that still has active children
-- ---------------------------------------------------------------------------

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
  -- All identifiers in this body are fully schema-qualified because
  -- search_path = '' disables unqualified resolution. Enum literals
  -- ('country' / 'province' / 'district') coerce against the typed
  -- column public.areas.level (type public.area_level) without
  -- name-lookup, so no explicit cast is required.

  -- Rule 1: country must have NULL parent
  IF NEW.level = 'country' THEN
    IF NEW.parent_id IS NOT NULL THEN
      RAISE EXCEPTION 'areas: country rows must have parent_id IS NULL'
        USING ERRCODE = 'check_violation';
    END IF;

  -- Rules 2 and 3: province/district require correct parent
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

    -- Rule 6: active child requires active parent
    IF NEW.deleted_at IS NULL AND v_parent.deleted_at IS NOT NULL THEN
      RAISE EXCEPTION 'areas: active child cannot reference deleted parent %', v_parent.id
        USING ERRCODE = 'check_violation';
    END IF;

    -- Rule 5: no cycles. Levels are linear so depth is bounded, but
    -- walk anyway as defense-in-depth.
    v_walk_id := v_parent.id;
    WHILE v_walk_id IS NOT NULL LOOP
      v_walk_steps := v_walk_steps + 1;
      IF v_walk_id = NEW.id THEN
        RAISE EXCEPTION 'areas: cycle detected involving %', NEW.id
          USING ERRCODE = 'check_violation';
      END IF;
      IF v_walk_steps > 8 THEN
        -- Defensive: hierarchy must not exceed 3 levels; runaway = corruption.
        RAISE EXCEPTION 'areas: hierarchy walk exceeded safe depth from %', NEW.id
          USING ERRCODE = 'check_violation';
      END IF;
      SELECT parent_id INTO v_walk_id FROM public.areas WHERE id = v_walk_id;
    END LOOP;
  END IF;

  -- Rule 4: neighborhood is not legal. The enum guard prevents this,
  -- but assert again so a future ALTER TYPE ADD VALUE does not silently
  -- unlock it without a paired migration update. pg_catalog.text is
  -- fully qualified for search_path = '' safety.
  IF NEW.level::pg_catalog.text NOT IN ('country', 'province', 'district') THEN
    RAISE EXCEPTION 'areas: level % is not permitted in Gate 4', NEW.level
      USING ERRCODE = 'check_violation';
  END IF;

  -- Rule 7: cannot soft-delete a parent that still has active children.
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

-- Lock down trigger function execute. Trigger invocation does not
-- require EXECUTE on the function (the trigger system invokes it on
-- behalf of the table), so revoking from public / anon / authenticated
-- does not affect trigger firing -- it just prevents direct
-- ad-hoc calls like SELECT public.tg_areas_enforce_hierarchy().
REVOKE ALL ON FUNCTION public.tg_areas_enforce_hierarchy()
  FROM public, anon, authenticated;

CREATE TRIGGER tg_areas_enforce_hierarchy
  BEFORE INSERT OR UPDATE ON public.areas
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_areas_enforce_hierarchy();

COMMIT;

-- Notes:
--   * ON DELETE RESTRICT on the self-FK is belt-and-suspenders; hard delete
--     is forbidden by the seed path and by Gate 3-style RPC patterns. The
--     restrict additionally prevents accidental cascade in psql.
--   * areas.code is nullable in 4-0. Province rows SHOULD carry the 2-digit
--     TR plate code; enforcement (NOT NULL for province) is left to the
--     seed file / admin RPC in the seed PR per the r4 open item.

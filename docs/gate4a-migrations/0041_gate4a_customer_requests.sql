-- Gate 4A — customer_requests core table
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Dependencies (must exist in dev before apply):
--   - public.op_type (enum)                       [Gate 4-0]
--   - public.currency_code (enum)                 [Gate 4-0]
--   - public.visibility (enum: private|workspace) [Gate 4-0]
--   - public.vocabulary_terms                     [Gate 4-0]
--   - public.vocabulary_terms_category_chk includes 'customer_request_status'
--                                                 [Gate 4A 0040 pre-migration]
--   - public.customers                            [Gate 3]
--   - private.tg_set_updated_at()                 [Gate 1]
--   - extensions.gen_random_uuid()                [Gate 1]
--   - public.trash_reason enum                    [Gate 3]
--
-- Out of scope (NOT created here): urgency, follow_up_cadence_days, notes,
-- description, summary, ai_summary, journal, denormalized customer fields.

BEGIN;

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

-- Foreign keys (no FK to auth.users by workspace convention).
-- customer FK is explicitly ON DELETE RESTRICT (Postgres default) for
-- reviewability: trashing/deleting a customer must not cascade-delete Talep;
-- Talep retention is independent of customer hard-delete.
ALTER TABLE public.customer_requests
  ADD CONSTRAINT customer_requests_customer_fk
    FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE RESTRICT,
  ADD CONSTRAINT customer_requests_status_term_fk
    FOREIGN KEY (status_term_id) REFERENCES public.vocabulary_terms(id);

-- Indexes
CREATE INDEX idx_cr_workspace        ON public.customer_requests(workspace_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_owner            ON public.customer_requests(owner_user_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_customer         ON public.customer_requests(customer_id)  WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_status_term      ON public.customer_requests(status_term_id);
CREATE INDEX idx_cr_visibility       ON public.customer_requests(workspace_id, visibility) WHERE deleted_at IS NULL;
CREATE INDEX idx_cr_purge_after      ON public.customer_requests(purge_after) WHERE purge_after IS NOT NULL;

-- updated_at trigger using existing Gate 1 helper
CREATE TRIGGER tg_customer_requests_set_updated_at
  BEFORE UPDATE ON public.customer_requests
  FOR EACH ROW
  EXECUTE FUNCTION private.tg_set_updated_at();

-- Validation trigger: status_term_id must reference a vocabulary_terms row
-- with category='customer_request_status'. New assignments may not use a
-- deprecated term. Existing rows whose status later becomes deprecated
-- remain readable (no trigger on read), but cannot be re-assigned to a
-- deprecated term going forward.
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

  -- Block NEW assignments of a deprecated status (INSERT, or UPDATE that
  -- changes status_term_id). Do not block updates that keep the same
  -- status_term_id, even if it later became deprecated.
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

-- Enable RLS (policies defined in 0043)
ALTER TABLE public.customer_requests ENABLE ROW LEVEL SECURITY;

COMMIT;

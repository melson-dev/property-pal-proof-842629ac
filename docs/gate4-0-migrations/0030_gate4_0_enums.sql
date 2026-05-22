-- Gate 4-0 — Hard control/protocol enums
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Scope:
--   * Four hard Postgres enums that are control/protocol values:
--     unlikely to be renamed/removed, used as hard equality keys by
--     RLS, RPC dispatch, or the matching engine.
--   * Additive-only after first apply (no DROP VALUE, no RENAME VALUE).
--   * Removal/rename requires a dedicated future migration gate.
--
-- Out of scope (intentionally NOT enums in Gate 4-0):
--   * property_type, room_count, purpose, building_age_bucket,
--     floor_preference  -> rows in public.vocabulary_terms (0031).
--   * feature_tag                                  -> own lookup table (0033).
--   * 'shared' / 'shared_link' / 'public' visibility values -> Gate 4D.
--   * 'neighborhood' / 'mahalle' area level        -> not in v1.

BEGIN;

CREATE TYPE public.op_type AS ENUM ('sale', 'rent');

-- Gate 4 ships only these two visibility values. DO NOT add 'shared',
-- 'shared_link', or 'public' here. Gate 4D adds shared via a separate
-- ALTER TYPE ... ADD VALUE migration.
CREATE TYPE public.visibility AS ENUM ('private', 'workspace');

-- 'neighborhood' / 'mahalle' is intentionally OMITTED. Adding it later
-- requires a dedicated migration AND seed plan.
CREATE TYPE public.area_level AS ENUM ('country', 'province', 'district');

-- Matching engine uses currency_code as a hard equality key in v1
-- (same-currency comparison only; no FX in Gate 4).
CREATE TYPE public.currency_code AS ENUM ('TRY', 'USD', 'EUR', 'GBP');

COMMIT;

-- Post-apply invariants (asserted by 0036 tests):
--   * enum_range(NULL::public.visibility) = ARRAY['private','workspace']
--   * enum_range(NULL::public.area_level) = ARRAY['country','province','district']
--   * enum_range(NULL::public.op_type)    = ARRAY['sale','rent']
--   * enum_range(NULL::public.currency_code) = ARRAY['TRY','USD','EUR','GBP']
--   * No ENUM types exist for property_type / room_count / purpose /
--     building_age_bucket / floor_preference.

# Gate 4B — Baseline Tests (REVIEW ONLY)

Static + smoke verification plan for `0070`–`0075`. No SQL run from this
file. Each test is identified `G4B-B-<area>-<n>`.

---

## 1. Parseability

| ID | Check |
|----|-------|
| G4B-B-PARSE-1 | `psql --single-transaction -f` over each of 0070..0075 in a scratch DB succeeds in order. |
| G4B-B-PARSE-2 | Replaying 0070..0075 a second time aborts deterministically (0070 raises `gate4b.vocab_category_check_drift`; 0071 succeeds via `ON CONFLICT DO NOTHING`; 0072 raises `gate4b_app_events.new_types_already_present`; 0073 fails on duplicate table; 0074 fails on duplicate policy; 0075 is idempotent). |

## 2. 0070 — vocab category pre-migration

| ID | Check |
|----|-------|
| G4B-B-VC-1 | After apply: `vocabulary_terms_category_chk` exists, exactly one CHECK by that name. |
| G4B-B-VC-2 | CHECK literal set (parsed via regexp + sorted COLLATE "C") equals exactly: `building_age_bucket, customer_request_status, floor_preference, property_status, property_type, purpose, room_count`. |
| G4B-B-VC-3 | Drift-replay against a DB missing any of `{property_type, room_count, purpose, building_age_bucket, floor_preference, customer_request_status}` aborts with `gate4b.vocab_category_check_drift`. |
| G4B-B-VC-4 | Replay against a DB that already includes `property_status` aborts with `gate4b.vocab_category_check_drift`. |

## 3. 0071 — property_status seed

| ID | Check |
|----|-------|
| G4B-B-PS-1 | Exactly 5 active `property_status` rows: slugs `{active, archived, passive, rented, sold}` (sorted). |
| G4B-B-PS-2 | label_keys are `property_status.<slug>` for each, sort_order ∈ {10,20,30,40,50}. |
| G4B-B-PS-3 | No raw Turkish strings stored on rows (display labels come from i18n via label_key). |
| G4B-B-PS-4 | If any target slug exists deprecated, Phase A aborts with `gate4b_seed.deprecated_target_slug`. |
| G4B-B-PS-5 | Re-running 0071 is a no-op for rows already present (no `updated_at` bump observable). |
| G4B-B-PS-6 | No other vocabulary categories receive new rows. |

## 4. 0072 — app_events CHECK

| ID | Check |
|----|-------|
| G4B-B-AE-1 | Pre-apply CHECK literal set equals the Gate 4A post-state 24-element baseline. |
| G4B-B-AE-2 | Post-apply CHECK literal set equals the 30-element target set including the 6 `property.*` canonical past-tense names. |
| G4B-B-AE-3 | Stale verbs (`property.create`, `property.update`, `property.change_visibility`, `property.trash`, `property.restore`) are absent both pre and post. |
| G4B-B-AE-4 | Manual probe (review-only smoke, NOT run from this file): inserting an `app_events` row with `event_type = 'property.created'` and minimal valid metadata succeeds; with `event_type = 'property.create'` is rejected by CHECK. (Executed by `scripts/check-gate4b-baseline.ps1`.) |

## 5. 0073 — properties table

| ID | Check |
|----|-------|
| G4B-B-TBL-1 | `public.properties` exists with the exact column set listed in the planning doc (§2). Column types and nullability match. |
| G4B-B-TBL-2 | RLS is enabled (`relrowsecurity = true`). |
| G4B-B-TBL-3 | All data CHECK constraints from §7 exist: `properties_title_len_chk`, `properties_price_nonneg_chk`, `properties_gross_sqm_nonneg_chk`, `properties_net_sqm_nonneg_chk`, `properties_net_le_gross_chk`, `properties_total_floors_nonneg_chk`, `properties_floor_le_total_chk`, `properties_floor_label_len_chk`, `properties_address_text_len_chk`. |
| G4B-B-TBL-4 | FKs exist: `properties_owner_contact_fk → contacts(id)`, `properties_property_type_term_fk`, `properties_room_count_term_fk`, `properties_building_age_term_fk`, `properties_status_term_fk → vocabulary_terms(id)`, `properties_area_fk → areas(id)`. |
| G4B-B-TBL-5 | Triggers exist: `tg_properties_set_updated_at`, `tg_properties_normalize_text_biu`, `tg_properties_validate_terms_biu`. The two SECURITY DEFINER trigger functions both have `proconfig` containing `search_path=""` and are revoked from `PUBLIC, anon, authenticated`. |
| G4B-B-TBL-6 | Indexes exist with the EXACT names + partial predicates: `properties_workspace_active_created_idx`, `properties_workspace_status_active_idx`, `properties_workspace_owner_active_idx`, `properties_workspace_area_active_idx`, `properties_owner_contact_active_idx`, `properties_workspace_trash_idx`, `properties_purge_after_trashed_idx`. |
| G4B-B-TBL-7 | NO `properties_visibility_*` index exists (low-cardinality column intentionally not indexed). NO GIN/trgm text-search index exists. |
| G4B-B-TBL-8 | Defensive INSERT probe (service-role only, since client has no DML): `floor=-1, total_floors=5` accepted (basement escape); `floor=6, total_floors=5` rejected by `properties_floor_le_total_chk`; `gross_sqm=80, net_sqm=100` rejected by `properties_net_le_gross_chk`; `price=-1` rejected; `floor_label = repeat('x', 65)` rejected. |
| G4B-B-TBL-9 | Service-role INSERT with `status_term_id` pointing at a `customer_request_status` row is rejected by `tg_properties_validate_terms` with category mismatch. |

## 6. 0074 — RLS + grants

| ID | Check |
|----|-------|
| G4B-B-RLS-1 | Helper pre-check: removing `public.current_user_is_workspace_member(uuid)` before 0074 apply causes apply to abort with `gate4b.helper_missing`. |
| G4B-B-RLS-2 | Exactly 2 SELECT policies on `public.properties`: `properties_select_owner_private`, `properties_select_workspace_visible`. NO INSERT/UPDATE/DELETE policy exists. |
| G4B-B-RLS-3 | `pg_class.relacl` and `information_schema.role_table_grants` for `authenticated` on `public.properties`: SELECT present; INSERT/UPDATE/DELETE/TRUNCATE/REFERENCES/TRIGGER/MAINTAIN absent. |
| G4B-B-RLS-4 | Same matrix for `anon`: NO privileges. For `PUBLIC`: NO write privileges. |
| G4B-B-RLS-5 | `service_role` retains its default ALL on `public.properties` (server flows unaffected). |
| G4B-B-RLS-6 | Read probe as user A (workspace member of W, owner of row R, private): visible. Read same row R as user B (member of W, not owner, private): NOT visible. Read same row R as user C (not member): NOT visible. Same row R flipped to `visibility = 'workspace'`: visible to A and B, NOT visible to C. |
| G4B-B-RLS-7 | Trashed row (`deleted_at IS NOT NULL`) is invisible under both SELECT policies regardless of role. |

## 7. 0075 — corrective revoke

| ID | Check |
|----|-------|
| G4B-B-REVOKE-1 | Apply against a DB with leaked write privileges produces a state matching G4B-B-RLS-3 / -4. |
| G4B-B-REVOKE-2 | Apply twice: no error (idempotent). |
| G4B-B-REVOKE-3 | service_role privileges unchanged. |

## 8. Negative — what must NOT exist after baseline

- No `app_events` rows inserted by any baseline migration.
- No GRANT statement against `anon`/`authenticated`/`PUBLIC` for any
  privilege except `SELECT` (and that only for `authenticated`).
- No `public.server_gate4b_*` function exists yet (RPC pack is 0077).
- No `private._internal_gate4b_*` function exists yet.
- No new column on any pre-existing table beyond the additions documented above.
- No change to Gate 4A tables, policies, grants, or RPCs.

> **Checker usage note:** `scripts/check-gate4b-baseline.ps1` accepts an
> optional `-ExpectNoRpc` switch. Use it immediately after baseline apply
> and before RPC pack apply to enforce the "no RPC wrappers/cores/helpers"
> checks. After the RPC pack (0077) and correctives (0081+) are applied,
> run the same script **without** `-ExpectNoRpc`; RPC presence is then
> reported as informational and does not fail baseline table/RLS/grant
> validations.

---

End of Gate 4B baseline test plan (review only).

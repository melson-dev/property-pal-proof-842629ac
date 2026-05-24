# Gate 4B — RPC Test Plan (REVIEW ONLY)

Static + runtime verification matrix for the consolidated RPC pack
(`0077_gate4b_rpc_pack.sql`). No test executed from this file. Each test
is identified `G4B-RPC-<area>-<n>`.

---

## 1. Static (catalog / source) checks

| ID | Check |
|----|-------|
| G4B-RPC-S-1 | Exactly 7 functions `public.server_gate4b_property_*`: create, update, set_status, set_visibility, trash, restore, default_list. |
| G4B-RPC-S-2 | Exactly 7 functions `private._internal_gate4b_property_*` mirroring the public set. |
| G4B-RPC-S-3 | Every `public.server_gate4b_*` is SECURITY DEFINER, returns jsonb, has `proconfig` containing `search_path=""`, EXECUTE granted only to `service_role`. |
| G4B-RPC-S-4 | Every `private._gate4b_*` and `_internal_gate4b_*` is ungranted to PUBLIC/anon/authenticated. |
| G4B-RPC-S-5 | No `auth.uid()` / `public.current_user_*` token anywhere in Gate 4B function bodies (public or private). |
| G4B-RPC-S-6 | No `insert into public.app_events` token in any Gate 4B function body. |
| G4B-RPC-S-7 | `server_gate4b_property_create` argument list contains both `_actor_user_id uuid` (arg 1) and `_workspace_id uuid`. |
| G4B-RPC-S-8 | Every mutation RPC body contains `for update` on `public.properties`. |
| G4B-RPC-S-9 | `_internal_gate4b_property_default_list` body contains `LIMIT _eff_limit OFFSET _eff_offset` and `count(*)`-equivalent (`jsonb_array_length`) is computed AFTER the filter. |
| G4B-RPC-S-10 | Invariant `DO` block §E exists and raises `gate4b.invariant_*` on violation (string scan). |
| G4B-RPC-S-11 | No `_changed := _changed \|\| '<lit>'` pattern anywhere in Gate 4B function bodies. Enforced by `scripts/check-gate4b-rpc-artifact.ps1`. Authors MUST use `array_append(_changed, '<lit>')`; otherwise PG raises `22P02 malformed array literal` at runtime (see corrective `0080_gate4b_corrective_update_array_append.sql`). |
| G4B-RPC-S-12 | Smoke must assert update real-change returns `metadata.changed_fields = ['<field>']`; update no-op returns `metadata.no_op === true` and writes no `app_events` row; clear-field path returns `changed_fields = ['<field>']` with the column NULL on the row; each successful Gate 4B mutation produces exactly one matching `public.app_events` row with sanitized metadata only. |

## 2. Apply-time (atomic transaction) checks

| ID | Check |
|----|-------|
| G4B-RPC-A-1 | Applying 0077 against a DB where 0070..0075 succeeded leaves all 14 functions present. |
| G4B-RPC-A-2 | Removing any function from the expected set (or dropping the `active` property_status seed row) and re-applying 0077 in a scratch DB triggers the corresponding `gate4b.*` typed error and rolls back the entire pack (no partial install of wrappers). |
| G4B-RPC-A-3 | Re-apply (idempotent) over an already-installed pack succeeds (CREATE OR REPLACE everywhere). |
| G4B-RPC-A-4 | After a successful apply, `pg_proc.proacl` matrix for the 7 wrappers matches §1 / G4B-RPC-S-3. |

## 3. Runtime — create

| ID | Scenario | Expected |
|----|----------|----------|
| G4B-RPC-CR-1 | service_role calls create with valid `_actor_user_id` + `_workspace_id` (actor is member), minimal args, omitted `_status_slug`. | DTO `{ ok:true, property_id, workspace_id, event_type:'property.created', subject_type:'property', subject_id=property_id, metadata:{} }`. Row has `status_term_id` resolved to `active`, `owner_user_id = _actor_user_id`, `visibility='private'`. |
| G4B-RPC-CR-2 | Same as CR-1 but actor is NOT a member of `_workspace_id`. | Raises `gate4b.not_workspace_member`. |
| G4B-RPC-CR-3 | `_status_slug='passive'`. | Row `status_term_id` resolves to the `passive` term id. |
| G4B-RPC-CR-4 | `_status_slug='unknown_slug'`. | Raises `gate4b.status_unknown`. |
| G4B-RPC-CR-5 | `_status_slug` provided but term has `deprecated_at IS NOT NULL`. | Raises `gate4b.status_unknown`. |
| G4B-RPC-CR-6 | `_owner_contact_id` non-null and belongs to same workspace, not trashed. | Insert succeeds. |
| G4B-RPC-CR-7 | `_owner_contact_id` belongs to a DIFFERENT workspace. | Raises `gate4b.owner_contact_wrong_workspace`. |
| G4B-RPC-CR-8 | `_owner_contact_id` is trashed. | Raises `gate4b.owner_contact_trashed`. |
| G4B-RPC-CR-9 | `_owner_contact_id` does not exist. | Raises `gate4b.owner_contact_not_found`. |
| G4B-RPC-CR-10 | `_price = -1`. | Raises `gate4b.price_negative`. |
| G4B-RPC-CR-11 | `_gross_sqm=80, _net_sqm=100`. | Raises `gate4b.net_gt_gross`. |
| G4B-RPC-CR-12 | `_floor=6, _total_floors=5`. | Raises `gate4b.floor_gt_total`. |
| G4B-RPC-CR-13 | `_floor=-1, _total_floors=5` (basement). | Accepted. |
| G4B-RPC-CR-14 | `_floor_label = repeat('x', 65)`. | Raises `gate4b.floor_label_too_long`. |
| G4B-RPC-CR-15 | `_title = '   '` (whitespace only). | Raises `gate4b.title_required`. |
| G4B-RPC-CR-16 | DTO metadata is exactly `{}` (no PII keys). | Holds. |

## 4. Runtime — update

| ID | Scenario | Expected |
|----|----------|----------|
| G4B-RPC-UP-1 | Owner updates `_title='New'` only. | DTO `event_type='property.updated'`, `metadata.changed_fields = ['title']`. |
| G4B-RPC-UP-2 | Non-owner workspace member attempts update. | Raises `gate4b.not_owner`. |
| G4B-RPC-UP-3 | Non-member attempts update. | Raises `gate4b.not_workspace_member`. |
| G4B-RPC-UP-4 | Update on a trashed row. | Raises `gate4b.property_in_trash`. |
| G4B-RPC-UP-5 | Update with no actual change (all NULL args, empty clear list). | DTO `metadata.no_op=true`; no UPDATE statement executed. |
| G4B-RPC-UP-6 | `_clear_fields=['price','floor_label']`. | Row cleared; `changed_fields` reflects cleared names. |
| G4B-RPC-UP-7 | `_clear_fields` contains a name not in the allow-list (e.g. `'title'`). | Raises `gate4b.update_field_invalid`. |
| G4B-RPC-UP-8 | Setting new `_owner_contact_id` to a different-workspace contact. | Raises `gate4b.owner_contact_wrong_workspace`. |
| G4B-RPC-UP-9 | Setting both `_gross_sqm=50` and `_net_sqm=60`. | Raises `gate4b.net_gt_gross`. |
| G4B-RPC-UP-10 | Setting `_floor=10` on a row with stored `total_floors=5`. | Raises `gate4b.floor_gt_total`. |
| G4B-RPC-UP-11 | `changed_fields` never contains a value, only field names. | Static + runtime check. |

## 5. Runtime — set_status

| ID | Scenario | Expected |
|----|----------|----------|
| G4B-RPC-SS-1 | Valid status transition `active → passive`. | DTO `event_type='property.status_changed'`, `metadata={ from_slug:'active', to_slug:'passive' }`. |
| G4B-RPC-SS-2 | Same target as current. | DTO `metadata={ no_op:true }`, no UPDATE executed. |
| G4B-RPC-SS-3 | Unknown slug. | Raises `gate4b.status_unknown`. |
| G4B-RPC-SS-4 | Slug is deprecated. | Raises `gate4b.status_unknown`. |
| G4B-RPC-SS-5 | Non-owner attempt. | Raises `gate4b.not_owner`. |

## 6. Runtime — set_visibility (future-proof)

| ID | Scenario | Expected |
|----|----------|----------|
| G4B-RPC-SV-1 | `private → workspace`. | DTO `event_type='property.visibility_changed'`, `metadata={ from:'private', to:'workspace' }`. |
| G4B-RPC-SV-2 | `workspace → workspace`. | DTO `metadata={ no_op:true }`. |
| G4B-RPC-SV-3 | UI v1 never calls this; it's a future-proof endpoint. | Documented; no UI test. |

## 7. Runtime — trash / restore

| ID | Scenario | Expected |
|----|----------|----------|
| G4B-RPC-TR-1 | Owner trashes with a valid `public.trash_reason` enum value. | Row sets `deleted_at = now()`, `purge_after = now() + 30 days`. DTO `event_type='property.trashed'`, `metadata={ reason:'<enum text>' }`. |
| G4B-RPC-TR-2 | Trash on already-trashed row. | Raises `gate4b.property_already_trashed`. |
| G4B-RPC-TR-3 | Restore on a trashed row. | Row sets `deleted_at=NULL`, `purge_after=NULL`. DTO `event_type='property.restored'`, `metadata={}`. `status_term_id` preserved. |
| G4B-RPC-TR-4 | Restore on a non-trashed row. | Raises `gate4b.property_not_trashed`. |

## 8. Runtime — default_list

| ID | Scenario | Expected |
|----|----------|----------|
| G4B-RPC-DL-1 | Workspace W has 3 active workspace-visible rows and 2 owner-private rows owned by user A. Default call as A. | Returns 5 items. |
| G4B-RPC-DL-2 | Same scenario, called as user B (member, not owner of the 2 private). | Returns 3 items (workspace-visible only); private rows excluded. The `next_offset` is NULL when fewer than `_limit` rows remain — there is no hidden-row count surfaced. |
| G4B-RPC-DL-3 | Trashed rows are excluded. | Holds. |
| G4B-RPC-DL-4 | `_limit=200` is clamped to 100. | Returns at most 100 items. |
| G4B-RPC-DL-5 | `_limit=0` is clamped to 1. | Returns at most 1 item. |
| G4B-RPC-DL-6 | `_offset` negative is clamped to 0. | Holds. |
| G4B-RPC-DL-7 | Result shape is exactly `{ ok:true, items:[...], next_offset:<int|null> }` — no `count`, no `total`, no hidden-row metric. | Holds. |
| G4B-RPC-DL-8 | DTO items DO NOT include `address_text` (PII). | Holds. |
| G4B-RPC-DL-9 | Non-member call. | Raises `gate4b.not_workspace_member`. |

## 9. Grants matrix

| ID | Check |
|----|-------|
| G4B-RPC-G-1 | `authenticated`, `anon`, `PUBLIC` cannot EXECUTE any `public.server_gate4b_*`. |
| G4B-RPC-G-2 | `service_role` CAN EXECUTE every `public.server_gate4b_*`. |
| G4B-RPC-G-3 | `service_role` CANNOT be exercised from the browser. (Documented contract; verified by `src/integrations/supabase/client.ts` containing only the publishable key.) |
| G4B-RPC-G-4 | Cores in `private` are not EXECUTE-granted to any client role. |

## 10. Negative invariants (whole-transaction rollback)

| ID | Setup | Expected |
|----|-------|----------|
| G4B-RPC-NI-1 | Patch `0077` to omit the `_workspace_id` parameter from `server_gate4b_property_create` (simulating drift). | Apply aborts with `gate4b.invariant_create_workspace_arg_missing` and rolls back; no wrapper remains installed. |
| G4B-RPC-NI-2 | Patch `0077` to insert into `public.app_events` from within a core. | Apply aborts with `gate4b.invariant_app_events_in_core`. |
| G4B-RPC-NI-3 | Patch `0077` to call `auth.uid()` from within a wrapper. | Apply aborts with `gate4b.invariant_auth_uid_in_wrapper`. |
| G4B-RPC-NI-4 | Patch `0077` to grant EXECUTE on a wrapper to `authenticated`. | Apply aborts with `gate4b.invariant_grant_leak`. |
| G4B-RPC-NI-5 | Patch `0077` to declare a wrapper without `SET search_path = ''`. | Apply aborts with `gate4b.invariant_search_path_not_empty`. |

---

End of Gate 4B RPC test plan (review only). No tests executed by this file.

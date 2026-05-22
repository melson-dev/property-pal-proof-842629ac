# Gate 4A — RPC layer (REVIEW ONLY)

Status: **review-only**. Do NOT copy into `supabase/migrations/`. Do NOT
implement TypeScript server functions yet. Do NOT emit any
`customer_request.*` events yet.

## Scope

This pack defines the SQL surface for the Gate 4A RPC layer that mediates
all writes to `public.customer_requests` and its join tables. It locks in:

- private `private._internal_gate4a_*` core RPCs (service-role internal)
- public `public.server_gate4a_*` wrappers (service-role only)
- one `default_list` RPC for read access
- grants, invariants, and an apply-time static check block
- a test matrix and the matching server-function contract spec

No row writes, no `app_events` writes, no UI, no Gate 4B, no Customer
Memory, no Activities.

## File map

| File | Purpose |
|---|---|
| `0052_gate4a_rpc_helpers.sql` | Internal helpers: workspace membership re-check, status slug resolver, metadata sanitizer, typed-error raiser, array-cap constants, structural invariants. |
| `0053_gate4a_rpc_core_create_update.sql` | `private._internal_gate4a_request_create`, `..._request_update`. |
| `0054_gate4a_rpc_core_status_visibility_trash_restore.sql` | `..._request_set_status`, `..._request_set_visibility`, `..._request_trash`, `..._request_restore`. |
| `0055_gate4a_rpc_core_set_prefs.sql` | `..._request_set_areas`, `..._request_set_features`, `..._request_set_vocab_purposes`, `..._request_set_vocab_property_types`, `..._request_set_vocab_room_counts`, `..._request_set_vocab_floor_prefs`, `..._request_set_vocab_building_age_prefs`. |
| `0056_gate4a_rpc_public_wrappers.sql` | `public.server_gate4a_*` wrappers + `public.server_gate4a_request_default_list`. **Each wrapper is immediately REVOKEd from `public, anon, authenticated` and GRANTed EXECUTE to `service_role` in the same file, directly after CREATE.** |
| `0057_gate4a_rpc_grants_and_invariants.sql` | Idempotent re-REVOKE/re-GRANT + apply-time `DO` invariant block (exact wrapper-name set, exact private-core-name set, Gate 1 membership helper signature via `to_regprocedure`, catalog-based SECURITY DEFINER + `search_path=''` check, sentinel-metadata contract). |
| `0058_gate4a_rpc_tests.md` | Static + runtime test matrix. |
| `0059_gate4a_server_function_contracts.md` | TS server function contracts that will consume these RPCs (no code). |
| `0060_gate4a_area_weight_check.sql` | DB-level backstop: NAMED CHECK `customer_request_areas_preferred_weight_range_chk` on `weight BETWEEN 0 AND 100`. Idempotent (skips if constraint already exists; asserts existing definition matches). |

## Atomic apply contract (CRITICAL)

**0052..0057 must be applied atomically as a single transaction.** Partial
install of the `public.server_gate4a_*` wrapper surface is NOT acceptable
under any circumstance. Two acceptable apply shapes:

1. **Preferred — one consolidated migration.** Concatenate 0052..0057 into
   one `supabase/migrations/<ts>_gate4a_rpc.sql` file wrapped in a single
   outer `BEGIN; ... COMMIT;` (this matches how prior gates were applied,
   e.g. Gate 3 0027/0028). The per-file `BEGIN/COMMIT` markers in
   0052..0057 are stripped during consolidation so the whole pack runs in
   one transaction.
2. **Acceptable fallback — separate files + abort-on-error.** Keep
   0052..0057 as six separate migration files (each already wrapped in
   its own `BEGIN; ... COMMIT;`) and run them under a wrapper that aborts
   on the first error (e.g. `psql --single-transaction
   --variable=ON_ERROR_STOP=1`). This still gives all-or-nothing semantics
   because the wrapper opens an outer transaction.

`0060_gate4a_area_weight_check.sql` may be applied either inside the same
consolidated migration or as a follow-up; it has no ordering dependency
on the wrapper surface.

If the apply fails mid-way, the immediate-revoke pattern in 0056 (each
wrapper is REVOKEd / GRANTed to `service_role` directly after `CREATE`)
already guarantees that any wrapper that DID make it into `pg_proc`
before the failure has no client-facing grant. The atomic-apply rule
above is the second line of defense.

## Architectural rules (locked from rpc planning pack)

1. **Service-role only.** Every `public.server_gate4a_*` RPC is
   `REVOKE ALL FROM PUBLIC, anon, authenticated` + `GRANT EXECUTE TO
   service_role`. Every `private._internal_gate4a_*` core RPC has no
   client grants.
2. **Actor is explicit.** First parameter of every mutation RPC is
   `_actor_user_id uuid`. Server fn sources it from `context.userId`.
3. **No end-user authorization helpers in RPC bodies.** No `auth.uid()`,
   no `public.current_user_*`. Authorization is row-derived inside the
   RPC body from the loaded `customer_requests` row (or, for create,
   from the loaded `customers` row).
4. **Workspace membership re-check** inside the RPC via
   `private._gate4a_assert_workspace_member(_actor_user_id, _workspace_id)`.
5. **Owner-only mutation.** `visibility='workspace'` grants read access
   only; writes still require `owner_user_id = _actor_user_id`.
6. **Platform admin has no CRM escape hatch.** Not consulted in any
   `gate4a` RPC body.
7. **Parent lock for set-pref.** Every set-pref RPC issues
   `SELECT ... FOR UPDATE` on `customer_requests` BEFORE any DELETE or
   INSERT on its join table.
8. **Atomic set-replacement.** Set-pref RPCs do delete+insert in one
   transaction. Overlap (preferred vs excluded) is rejected at RPC
   level; DB triggers remain as backstop.
9. **Narrow typed args.** `jsonb` is used only for UUID arrays,
   `{area_id, weight}` pairs, and the returned DTO/metadata.
10. **Status resolver.** `create` resolves `_status_slug='open'` to the
    active `customer_request_status` term. `set_status` rejects
    deprecated slugs (`gate4a.status_deprecated`) and unknown slugs
    (`gate4a.status_invalid_slug`). Restore preserves `status_term_id`.
11. **Trash/restore.** Trash sets `deleted_at = now()`,
    `deleted_by = _actor_user_id`, `purge_after = now() + interval '30 days'`.
    Restore clears those three fields and preserves `status_term_id`.
    Restore requires owner to still be an active workspace member.
12. **Visibility no-op** returns ok, emits no event, does not bump
    `updated_at`. DTO carries `metadata.no_op = true` so the server fn
    skips `recordEventBestEffort`.
13. **Caps.** `areas <= 64` (preferred + excluded each), `features <= 64`
    each, vocab category <= 32. Enforced at the wrapper level AND inside
    the core RPC.
14. **Weight range.** `0..100`. Out-of-range → `gate4a.area_weight_out_of_range`.
15. **Typed errors.** `RAISE EXCEPTION USING ERRCODE='P0001',
    MESSAGE='gate4a.<snake_case>'`. Server fn mapper extracts prefix;
    unknown collapses to `gate4a.internal_error`.
16. **PII-safe DTO metadata.** Allow-list only: visibility enum, trash
    reason enum, approved status slugs (`open|paused|fulfilled|cancelled`),
    integer counts, `category` enum, `changed_fields` string array of
    column names. **Disallowed:** budget, sqm, area IDs/slugs/names,
    feature IDs/slugs/labels, vocab selections, customer/contact names,
    email, phone, free text, raw payloads, old/new row dumps.
17. **DTO shape (every mutation):** `{ ok, request_id, workspace_id,
    customer_id, event_type, subject_type='customer_request',
    subject_id=request_id, metadata }`.
18. **`default_list` RPC.** Service-role only. Re-asserts workspace
    membership. Returns only actor-visible rows (owner-private OR
    workspace-visibility) joined to non-trashed customers. No total
    count over hidden rows. No subquery that leaks private foreign IDs
    through workspace-readable customers.

## Open questions

None. All 16 resolved in `docs/gate4a-rpc-planning/open-questions.md`.

## Readiness

Ready for Codex review of the SQL/RPC docs. After Codex approves, the
next step is the actual migration PR (apply 0052–0057 + add the
`customer_request_areas_preferred.weight CHECK (weight BETWEEN 0 AND 100)`
schema invariant in the same file or a follow-up file). Server-function
implementation is a separate PR.

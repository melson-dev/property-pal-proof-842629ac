# Current Status

## What works today (live in preview)

- **Auth:** email/password signup + login. Google OAuth wired via
  Lovable broker. `on_auth_user_created` trigger creates the profile +
  personal workspace.
- **Contacts:** list, create, detail view, edit, trash, restore — all
  via Gate 3 RPCs. `app_events` rows emitted per action.
- **Customers:** create-from-contact, list, detail view, assign,
  change status, trash, restore — all via Gate 3 RPCs.
- **Storage:** Gate 2 buckets + intent-based signed upload flow exist
  at the schema and server-function layer. No UI surface yet uses it.
- **Vocabulary / areas / feature tags (Gate 4-0):** seeded and readable.
- **Customer Requests schema (Gate 4A):** table + joins + RLS + grants
  + seed (`customer_request_status` vocabulary) + extended
  `app_events.event_type` CHECK are applied.
- **Customer Requests RPC layer (Gate 4A RPC):** ✅ applied and verified
  green on the own-Supabase proof DB. 13 private mutation cores + 14
  public wrappers (incl. `server_gate4a_request_default_list`), all
  SECURITY DEFINER with empty `search_path`, EXECUTE granted to
  `service_role` only, area weight CHECK 0..100 enforced, 0
  `customer_request.*` events post-install. No write path is callable
  from the application yet because the TypeScript server functions on
  top of these RPCs have not been written.
- **Properties schema (Gate 4B):** `properties` table + indexes +
  triggers + vocab-category CHECK triggers + data CHECKs + RLS + grants
  applied.
- **Properties RPC layer (Gate 4B RPC):** ✅ applied and verified green
  on the own-Supabase proof DB. 7 private mutation cores + 7 public
  wrappers (incl. `server_gate4b_property_default_list`), all SECURITY
  DEFINER with empty `search_path`, EXECUTE granted to `service_role`
  only, 0 forbidden-token leaks post-install.
- **Properties TypeScript server functions (Gate 4B TS):** ✅ implemented
  and smoke-tested green (16/16). Handlers: createProperty,
  listDefaultProperties, updateProperty, setPropertyStatus,
  trashProperty, restoreProperty. All `property.*` app_events are
  persisted and sanitized (`changed_fields` is `string[]`, no raw
  payload/row diffs leaks). Corrective migrations 0081 and 0080 applied
  and verified.
- **Gate 4B minimal Portföyler UI:** ✅ Implemented. Route `/properties`
  with create dialog, list table (inline status quick-action, edit,
  trash with reason), empty state, and i18n label cleanup. Manual
  smoke passed for create/list/status/trash.

## What is wired but unverified end-to-end

- Storage signed-upload flow: server functions exist, no live UI smoke
  yet.
- Cron endpoint `src/routes/api/public/cron/cleanup-temp-uploads.ts`:
  implemented and unit-tested, not yet scheduled.

## What is no longer paused

- **Gate 4A RPC apply.** Consolidated artifact
  (SHA-256 `439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81`;
  re-baselined after provenance review — prior unreproducible handoff SHA
  `92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7` is
  superseded. Surface: **13 private mutation cores + 14 public wrappers,
  `default_list` is a public read RPC.**) has been applied on the own-
  Supabase proof DB via `scripts/replay-gate4a-rpc.ps1` and verified by
  `scripts/check-gate4a-rpc.ps1` and `scripts/check-grants-global.ps1`.

## Historical context (why Gate 4A RPC was previously paused)

The **old Lovable Cloud project** could not apply the Gate 4A RPC
artifact. Lovable Cloud's managed Supabase did not expose a migration
DB URL with sufficient privileges, and the available apply paths either:
- chunked the script and broke the required single outer transaction, or
- ran as a role without the privileges some `private` schema operations
  require.

The applied-as-one-script requirement is structural, not cosmetic — the
artifact's invariants (`0057`) assume the helper functions, internal
implementations, and public wrappers all become visible atomically. The
own-Supabase proof migration was undertaken specifically to unblock this
apply, and it succeeded.

## Current decision

The **own-Supabase proof migration** is now green through Gate 4B
minimal UI. Gate 4A baseline, RPC, UI, and TypeScript server
functions are functionally stable. Gate 4B baseline, RPC, corrective
migrations 0080/0081, TypeScript server functions (16/16 smoke pass),
and minimal Portföyler UI are all applied, verified, and smoke-tested.

Next step: **defer full Gate 4B UI polish** (detail page, restore
surface, photos, advanced fields) until higher-priority gates are
addressed. Customer Memory, Activities, Matching, and AI features
remain deferred.

The original Lovable Cloud project remains **untouched and fully
operational as the fallback** for at least 30 days after any cutover.


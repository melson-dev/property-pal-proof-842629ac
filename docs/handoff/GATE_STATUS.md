# Gate Status

Snapshot as of handoff. Update this file when status changes.

| Gate | Scope | Status |
|---|---|---|
| **Gate 1** | Extensions, schemas, enums, core tables (profiles, workspaces, workspace_members, platform_admins, platform_admin_audit), private helpers, RLS, grants, signup trigger | ✅ Applied |
| **Gate 2** | Storage buckets, storage helpers, storage.objects RLS, `app_events` (append-only), `storage_upload_intents`, `rate_limit_counters`, grants | ✅ Applied |
| **Gate 3** | `contacts`, `customers` tables; indexes; helpers; triggers; RLS; app_events check extension; `server_gate3_*` RPC layer (create/update/trash/restore for contacts; create/update/assign/change_status/trash/restore for customers) | ✅ Applied |
| **Gate 4-0** | Shared vocabulary: enums, `vocabulary_terms`, `areas` (country/province/district hierarchy), `feature_tag`, RLS, grants | ✅ Applied |
| **Gate 4A schema** | `customer_requests` table, join tables (areas preferred/excluded, features required/excluded), RLS, grants | ✅ Applied |
| **Gate 4A seed** | `customer_request_status` vocabulary seed | ✅ Applied |
| **Gate 4A app_events CHECK** | Extended `app_events.event_type` allow-list to include `customer_request.*` events | ✅ Applied |
| **Gate 4A RPC** | `private._internal_gate4a_request_*` + `public.server_gate4a_request_*` wrappers + grants/invariants + area weight CHECK | ✅ Applied (own-Supabase proof DB) — 13 private cores, 14 public wrappers, `default_list` present, all SECURITY DEFINER fns have empty `search_path`, no PUBLIC/anon/authenticated EXECUTE on wrappers, weight CHECK 0..100 validated, 0 `customer_request.*` events post-install. |
| **Gate 4A UI (MVP)** | Customer Request create / list / status quick action, inline budget+sqm validation, visibility hidden + always `private` | ✅ Functionally stable — advanced criteria UI and detail page deferred. |
| **Gate 4B schema** | `properties` table + indexes + triggers + vocab-category CHECK + data CHECKs + RLS + grants | ✅ Applied |
| **Gate 4B RPC** | `private._internal_gate4b_property_*` + `public.server_gate4b_property_*` wrappers + grants/invariants | ✅ Applied (own-Supabase proof DB) — 7 private cores, 7 public wrappers, `default_list` present, all SECURITY DEFINER fns have empty `search_path`, no PUBLIC/anon/authenticated EXECUTE on wrappers, 0 forbidden-token leaks post-install. |
| **Gate 4B TypeScript server functions** | Property create / list / update / status / trash / restore handlers + schemas + error/sanitize layers | ✅ Implemented and smoke-tested green (16/16). |
| **Gate 4B UI** | Property create / list / detail / status / trash / restore | ⛔ Not started. Next: prepare minimal UI plan, then implement. |
| **Customer Memory** | Per-customer durable notes / facts | ⛔ Not started |
| **Activities** | Calls, viewings, follow-ups, tasks | ⛔ Not started |
| **Matching** | Property ↔ customer request matching | ⛔ Not started |
| **Documents** | Generated PDFs | ⛔ Not started |
| **Plan limits / billing** | SaaS commercialization | ⛔ Not started |

## Gate 4A RPC artifact (applied)

- Artifact path on the proof workstation: `.generated/gate4a_rpc_consolidated.sql`
  (historical handoff path: `/mnt/documents/gate4a_rpc_consolidated.sql`).
- SHA-256: `439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81`
  (re-baselined after provenance review; prior unreproducible handoff SHA
  `92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7` is
  superseded. Surface composition: **13 private mutation cores + 14 public
  wrappers, with `default_list` as a public read RPC.**)
- Was applied as **one script, one outer transaction, no chunking** via
  `scripts/replay-gate4a-rpc.ps1` on the own-Supabase proof DB.
- Historical context: the **old Lovable Cloud project** could NOT apply
  this artifact (Cloud's apply paths either chunked the script or ran
  without sufficient privileges for some `private` schema operations).
  That is why the own-Supabase proof migration path was taken. The Cloud
  project remains untouched as the fallback.
- Source files consolidated (apply order preserved):
  `0052_gate4a_rpc_helpers.sql`, `0053_gate4a_rpc_core_create_update.sql`,
  `0054_gate4a_rpc_core_status_visibility_trash_restore.sql`,
  `0055_gate4a_rpc_core_set_prefs.sql`,
  `0056_gate4a_rpc_public_wrappers.sql`,
  `0057_gate4a_rpc_grants_and_invariants.sql`,
  `0060_gate4a_area_weight_check.sql`.
- `0060_gate4a_area_weight_check.sql` is **inside** the consolidated
  artifact; it is NOT applied as a separate step.

## Still forbidden until Gate 4A server functions exist and are verified

Gate 4A RPC is installed at the DB level, but the application surface
above it is not yet wired. Until the Gate 4A TypeScript server functions
exist and are end-to-end verified:

- Do not emit any `customer_request.*` app_event from elsewhere.
- Do not build UI for customer requests (no callable path yet from the
  browser).
- Do not start Gate 4B properties work.
- Do not start Customer Memory or Activities.


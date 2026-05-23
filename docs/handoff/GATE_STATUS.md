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
| **Gate 4A RPC** | `private._internal_gate4a_request_*` + `public.server_gate4a_request_*` wrappers + grants/invariants + area weight CHECK | ⏸ **PAUSED** — consolidated artifact prepared and verified, **not applied**. See `KNOWN_BLOCKERS.md`. |
| **Gate 4B** | Properties (listings) | ⛔ Not started |
| **Customer Memory** | Per-customer durable notes / facts | ⛔ Not started |
| **Activities** | Calls, viewings, follow-ups, tasks | ⛔ Not started |
| **Matching** | Property ↔ customer request matching | ⛔ Not started |
| **Documents** | Generated PDFs | ⛔ Not started |
| **Plan limits / billing** | SaaS commercialization | ⛔ Not started |

## Paused Gate 4A RPC artifact

- Path: `/mnt/documents/gate4a_rpc_consolidated.sql`
- SHA-256: `439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81`
  (re-baselined after provenance review; prior unreproducible handoff SHA
  `92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7` is
  superseded. Surface composition: **13 private mutation cores + 14 public
  wrappers, with `default_list` as a public read RPC.**)
- Must be applied as **one script, one outer transaction, no chunking.**
- Source files consolidated (apply order preserved):
  `0052_gate4a_rpc_helpers.sql`, `0053_gate4a_rpc_core_create_update.sql`,
  `0054_gate4a_rpc_core_status_visibility_trash_restore.sql`,
  `0055_gate4a_rpc_core_set_prefs.sql`,
  `0056_gate4a_rpc_public_wrappers.sql`,
  `0057_gate4a_rpc_grants_and_invariants.sql`,
  `0060_gate4a_area_weight_check.sql`.
- `0060_gate4a_area_weight_check.sql` is **inside** the consolidated
  artifact; do NOT apply it as a separate step.

## Forbidden until Gate 4A RPC is applied AND verified green

- Emitting any `customer_request.*` app_event from server functions.
- Implementing TypeScript server functions that call
  `server_gate4a_request_*` RPCs.

- Building UI for customer requests.
- Starting Gate 4B properties work.
- Starting Customer Memory or Activities.

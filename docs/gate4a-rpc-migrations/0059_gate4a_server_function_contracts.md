# Gate 4A — server-function contracts (REVIEW ONLY)

This document specifies the TanStack `createServerFn` contracts that will
wrap the `public.server_gate4a_*` RPCs. **No TypeScript is implemented in
this PR.** The contracts here lock in the call shape, the error mapper,
and the event allow-list extension so that Codex can review them
alongside the SQL.

## Module layout

- `src/lib/customer-requests.schemas.ts` — Zod input schemas. **Never**
  declares `_actor_user_id`, `actor_user_id`, `userId`, `owner_user_id`,
  or `created_by`. Static test G4A-S13 enforces this.
- `src/lib/customer-requests.functions.ts` — `createServerFn` exports.
  Imports `customer-requests.server.ts` via dynamic `await import()`
  inside `.handler()`. No static import of `client.server.ts`.
- `src/lib/customer-requests.server.ts` — server-only. Imports
  `supabaseAdmin`. Issues exactly one `supabaseAdmin.rpc(...)` per
  exported function and zero direct `from(...)` writes against
  `customer_requests*`.
- `src/lib/gate4a-errors.server.ts` — `mapGate4aRpcError(err): { code }`.
  Extracts `gate4a.<snake_case>` from `err.message`; unknowns collapse
  to `gate4a.internal_error`. Never returns the raw PG message.
- `src/lib/gate4a-ui-errors.ts` — UI-side code → translation key map.
  Unit test asserts set-equality with `KNOWN` in
  `gate4a-errors.server.ts`.

## Actor sourcing (hard rule)

Every server-fn handler does, exactly:

```ts
.middleware([requireSupabaseAuth])
.handler(async ({ data, context }) => {
  const actorUserId = context.userId;       // ONLY source
  const { supabaseAdmin } = await import('@/integrations/supabase/client.server');
  const { data: dto, error } = await supabaseAdmin.rpc('server_gate4a_request_*', {
    _actor_user_id: actorUserId,
    ...mappedFromData,
  });
  if (error) throw mapGate4aRpcError(error);
  await recordEventBestEffortIfNotNoOp(dto);
  return dto;
})
```

Static test G4A-S14 greps for `context.userId` in every handler and
forbids `data._actor_user_id` / `data.actor_user_id`.

## Function exports (one per RPC)

| Server fn | RPC |
|---|---|
| `createCustomerRequest` | `server_gate4a_request_create` |
| `updateCustomerRequest` | `server_gate4a_request_update` |
| `setCustomerRequestStatus` | `server_gate4a_request_set_status` |
| `setCustomerRequestVisibility` | `server_gate4a_request_set_visibility` |
| `trashCustomerRequest` | `server_gate4a_request_trash` |
| `restoreCustomerRequest` | `server_gate4a_request_restore` |
| `setCustomerRequestAreas` | `server_gate4a_request_set_areas` |
| `setCustomerRequestFeatures` | `server_gate4a_request_set_features` |
| `setCustomerRequestVocabPurposes` | `server_gate4a_request_set_vocab_purposes` |
| `setCustomerRequestVocabPropertyTypes` | `server_gate4a_request_set_vocab_property_types` |
| `setCustomerRequestVocabRoomCounts` | `server_gate4a_request_set_vocab_room_counts` |
| `setCustomerRequestVocabFloorPrefs` | `server_gate4a_request_set_vocab_floor_prefs` |
| `setCustomerRequestVocabBuildingAgePrefs` | `server_gate4a_request_set_vocab_building_age_prefs` |
| `listDefaultCustomerRequests` | `server_gate4a_request_default_list` |

## Metadata allow-list (CANONICAL — aligned with SQL DTOs)

This is the single source of truth for `app_events.metadata` keys
emitted by `customer_request.*` events. SQL DTOs in 0053–0055 produce
exactly these keys (plus the transient `no_op` / `slug_redacted`
sentinels described below); the server fn drops any key not on this list
before insert.

```ts
// src/lib/app-events.server.ts — Gate 4A extension
'customer_request.created':            [],
'customer_request.updated':            ['changed_fields'],
'customer_request.visibility_changed': ['from', 'to'],
'customer_request.status_changed':     ['from_slug', 'to_slug'],
'customer_request.trashed':            ['reason'],
'customer_request.restored':           [],
'customer_request.areas_set':          ['preferred_count', 'excluded_count'],
'customer_request.features_set':       ['required_count', 'excluded_count'],
'customer_request.vocab_set':          ['category', 'count'],
```

### Sentinel keys (NEVER persisted to `app_events.metadata`)

The SQL DTOs may carry the following transient sentinels. The server
function MUST detect them and act as described; they are control
signals between SQL and the server fn, never event metadata.

- `metadata.no_op: true` — emitted by SQL on visibility / status /
  update no-ops. **Server fn action:** skip `recordEventBestEffort`
  entirely. **Persistence:** NEVER. Runtime test RPC-S23 asserts
  zero `app_events` rows have `metadata ? 'no_op'`.
- `metadata.from_slug.slug_redacted` / `metadata.to_slug.slug_redacted`
  — historically reserved for unapproved status slugs. Because
  `set_status` validates the slug against the approved set
  (`open|paused|fulfilled|cancelled`) at the RPC layer and rejects
  anything else with `gate4a.status_invalid_slug`, this sentinel
  **must never appear** in a successful DTO. **Persistence:** NEVER.
  If a future code path somehow emits it, the server fn drops the
  entire `from_slug`/`to_slug` key before insert rather than
  persisting either a redaction object or a sentinel string. Runtime
  test RPC-S24 asserts zero `app_events` rows contain the
  `slug_redacted` key under either slug field.

`customer_request.status_changed` event metadata, after server-fn
filtering, contains only:
- `from_slug` — JSON scalar string ∈ `{open, paused, fulfilled, cancelled}`
- `to_slug`   — JSON scalar string ∈ `{open, paused, fulfilled, cancelled}`
Asserted by RPC-S25.

### Value-level invariants (asserted by RPC-S8 / RPC-S9)

- Status slugs in `from_slug` / `to_slug` are only one of:
  `open`, `paused`, `fulfilled`, `cancelled`. Any other slug is
  redacted before insert.
- `from` / `to` for visibility carry only the `public.visibility` enum
  text representation.
- `reason` carries only the `public.trash_reason` enum text representation.
- `category` (vocab_set) is one of: `purposes`, `property_types`,
  `room_counts`, `floor_prefs`, `building_age_prefs` (the table-suffix
  label, NOT the underlying `vocabulary_terms.category` value).
- `count`, `preferred_count`, `excluded_count`, `required_count` are
  non-negative integers.
- `changed_fields` is a string array of column names only — no values.

### Disallowed (must never appear)

`budget_min`, `budget_max`, `min_gross_sqm`, `max_gross_sqm`,
`currency_code`, `op_type`, `area_id`, `area_slug`, `area_name`,
`feature_tag_id`, `feature_slug`, `feature_label`, `term_id`, `slug`,
`name`, `email`, `phone`, `raw`, `payload`, `old`, `new`, or any
free-text field.

## Typed error catalog (server → UI)

`gate4a.not_workspace_member`, `gate4a.not_owner`,
`gate4a.customer_required`, `gate4a.customer_not_found`,
`gate4a.customer_trashed`, `gate4a.request_required`,
`gate4a.request_not_found`, `gate4a.request_in_trash`,
`gate4a.request_already_trashed`, `gate4a.request_not_trashed`,
`gate4a.workspace_required`, `gate4a.visibility_required`,
`gate4a.trash_reason_required`, `gate4a.budget_range_invalid`,
`gate4a.sqm_range_invalid`, `gate4a.update_field_invalid`,
`gate4a.status_invalid_slug`, `gate4a.status_deprecated`,
`gate4a.areas_overlap`, `gate4a.areas_cap_exceeded`,
`gate4a.area_weight_out_of_range`, `gate4a.area_deleted`,
`gate4a.features_overlap`, `gate4a.features_cap_exceeded`,
`gate4a.feature_deprecated`, `gate4a.vocab_wrong_category`,
`gate4a.vocab_cap_exceeded`, `gate4a.internal_error`.

## Open questions

None. Ready for Codex review of the SQL/RPC docs above.

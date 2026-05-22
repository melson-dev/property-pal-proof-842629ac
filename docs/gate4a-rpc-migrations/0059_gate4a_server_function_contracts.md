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

## app_events allow-list extension (planned, not applied)

`src/lib/app-events.server.ts` will gain 9 entries:

```ts
'customer_request.created':            [],
'customer_request.updated':            ['changed_fields'],
'customer_request.visibility_changed': ['from','to'],
'customer_request.status_changed':     ['from_slug','to_slug'],
'customer_request.trashed':            ['reason'],
'customer_request.restored':           [],
'customer_request.areas_set':          ['preferred_count','excluded_count'],
'customer_request.features_set':       ['required_count','excluded_count'],
'customer_request.vocab_set':          ['category','count'],
```

Server fn drops any key not on this list before insert. If
`dto.metadata.no_op === true`, the server fn skips
`recordEventBestEffort` entirely (covers both `set_visibility` no-op and
`update` no-op).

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

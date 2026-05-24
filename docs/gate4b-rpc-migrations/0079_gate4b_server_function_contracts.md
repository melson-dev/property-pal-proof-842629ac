# Gate 4B — TypeScript Server-Function Contracts (REVIEW ONLY)

Specification for the TS layer that sits between the UI and the
`public.server_gate4b_property_*` RPCs. No TS code authored from this
file. Files referenced here will be created in the next gate.

Source-of-truth references:
- RPC pack: `docs/gate4b-rpc-migrations/0077_gate4b_rpc_pack.sql`
- Event allow-list: `docs/gate4-security/event-metadata-allowlist.md` §4.3
- Planning: `docs/gate4b-planning/README.md` v4 §5, §8, §9, §10
- Gate 4A precedent: `docs/gate4a-rpc-migrations/0059_gate4a_server_function_contracts.md`

---

## 0. Files to be created (next gate, not now)

- `src/lib/properties.functions.ts` — `createServerFn` definitions
  (called by UI via `useServerFn`).
- `src/lib/properties.server.ts` — server-only helpers, RPC adapters,
  metadata builders, event recording.
- `src/lib/properties.schemas.ts` — Zod schemas for serverFn inputs.
- `src/lib/gate4b-errors.server.ts` — error mapping from `gate4b.*` PG
  codes to UI codes.
- `src/lib/gate4b-ui-errors.ts` — UI-side enum of error codes + i18n
  keys.
- `src/lib/i18n/crm.ts` — new `prop.*` namespace for Turkish copy.

---

## 1. Auth + workspace plumbing

- Every mutation serverFn uses `.middleware([requireSupabaseAuth])`.
- `context.userId` (from `requireSupabaseAuth`) is the ONLY source of
  `_actor_user_id`. Inputs schemas MUST NOT contain `actor_user_id` /
  `userId` / `owner_user_id`.
- `_workspace_id` for `create` is resolved by `useCurrentWorkspace()`
  on the client and passed as `workspace_id` in the input. The server
  function re-validates ownership by calling the RPC; RPC validates
  membership inside the SECURITY DEFINER body. Browser is not trusted.
- For non-create RPCs the row's workspace is determined by the RPC
  itself (loads + locks the row first), so `workspace_id` is not in
  the serverFn input.

---

## 2. Input schemas (Zod, in `properties.schemas.ts`)

Field-level validation mirrors the SQL CHECKs from
`docs/gate4b-migrations/0073_gate4b_properties.sql` so ZodErrors surface
inline and never blank-screen the UI.

```ts
// Sketch — actual Zod authored in implementation gate.
const PropertyCreateInput = z.object({
  workspace_id: z.string().uuid(),
  title: z.string().trim().min(1).max(200),
  op_type: z.enum(['sale','rent']),
  currency_code: z.enum(['TRY','USD','EUR','GBP']).default('TRY'),
  status_slug: z.enum(['active','passive','sold','rented','archived']).optional(),
  owner_contact_id: z.string().uuid().nullable().optional(),
  property_type_term_id: z.string().uuid().nullable().optional(),
  room_count_term_id:    z.string().uuid().nullable().optional(),
  building_age_term_id:  z.string().uuid().nullable().optional(),
  price:    z.number().nonnegative().nullable().optional(),
  area_id:  z.string().uuid().nullable().optional(),
  address_text: z.string().trim().max(1024).nullable().optional(),
  gross_sqm: z.number().nonnegative().nullable().optional(),
  net_sqm:   z.number().nonnegative().nullable().optional(),
  floor:        z.number().int().nullable().optional(),
  floor_label:  z.string().trim().max(64).nullable().optional(),
  total_floors: z.number().int().nonnegative().nullable().optional(),
  visibility: z.enum(['private','workspace']).default('private')
})
.superRefine((v, ctx) => {
  if (v.net_sqm != null && v.gross_sqm != null && v.net_sqm > v.gross_sqm) {
    ctx.addIssue({ code: 'custom', path: ['net_sqm'], message: 'prop.error.net_gt_gross' });
  }
  if (v.floor != null && v.total_floors != null && v.floor >= 0 && v.floor > v.total_floors) {
    ctx.addIssue({ code: 'custom', path: ['floor'], message: 'prop.error.floor_gt_total' });
  }
});
```

Similar shapes for `Update`, `SetStatus`, `SetVisibility`, `Trash`,
`Restore`, `DefaultList`. `actor_user_id` / `owner_user_id` keys are
forbidden — schema tests assert this.

---

## 3. RPC adapter contracts (`properties.server.ts`)

Each adapter:

1. Calls the corresponding `server_gate4b_property_*` via the
   `service_role` `supabaseAdmin` client (never the browser
   `supabase` client).
2. Receives a DTO `{ ok, ..., event_type, subject_type, subject_id, metadata }`.
3. Builds a sanitized metadata object using the per-event allow-list
   below.
4. Calls `recordEventBestEffort({ event_type, workspace_id, actor_user_id, subject_type, subject_id, metadata })`.
   - The actual API in `src/lib/app-events.server.ts` takes a SINGLE
     `RecordEventArgs` object that includes `event_type` and
     `actor_user_id`. It does NOT derive the actor from any ambient
     auth context.
   - The serverFn passes `context.userId` (from `requireSupabaseAuth`)
     as `actor_user_id` explicitly. The DTO's `subject_*` and
     `event_type` come straight from the RPC.
   - `recordEventBestEffort` already filters `metadata` against
     `METADATA_ALLOWLIST[event_type]`, but the serverFn STILL builds
     `metadata` defensively via the per-event sanitizer in §4 so that
     forbidden values are dropped before the second-layer key filter
     ever sees them.
5. Returns the DTO to the serverFn caller, stripping the audit-control
   fields (`event_type`, `subject_type`, `subject_id`, `metadata`) so
   the UI never re-constructs an event row.

The serverFn NEVER trusts a DTO-supplied `actor_user_id`. The audit
row's `actor_user_id` is always `context.userId`.

### Prerequisite: `app-events.server.ts` must list every Gate 4B event

Before the first Gate 4B serverFn ships, append the canonical past-tense
event names to the `EventType` union and `METADATA_ALLOWLIST` in
`src/lib/app-events.server.ts`:

```ts
| 'property.created'
| 'property.updated'
| 'property.status_changed'
| 'property.visibility_changed'
| 'property.trashed'
| 'property.restored'

// METADATA_ALLOWLIST additions:
'property.created':            [],
'property.updated':            ['changed_fields'],
'property.status_changed':     ['from_slug', 'to_slug'],
'property.visibility_changed': ['from', 'to'],
'property.trashed':            ['reason'],
'property.restored':           [],
```

Sending an unknown `event_type` to `recordEventBestEffort` is silently
dropped today; the static test must also assert these entries exist.

---

## 4. Per-event metadata builder (PII-safe; mirrors allow-list §4.3)

| event_type                  | builder output                                         |
|-----------------------------|--------------------------------------------------------|
| `property.created`          | `{}`                                                   |
| `property.updated`          | `{ changed_fields: string[] }` — names only, dropped if empty or `no_op:true` (no event emitted) |
| `property.status_changed`   | `{ from_slug, to_slug }` — slug values redacted to `{ slug_redacted:true }` if not in approved set; suppressed entirely when DTO carries `no_op:true` |
| `property.visibility_changed` | `{ from, to }` — visibility enum values only; suppressed when `no_op:true` |
| `property.trashed`          | `{ reason }` — `trash_reason` enum value as text       |
| `property.restored`         | `{}`                                                   |

Sanitizer rules (enforced in `properties.server.ts` + cross-checked
by `src/lib/app-events.server.ts`'s second-layer `METADATA_ALLOWLIST`):

- Drop any key not on the per-event allow-list.
- Drop sentinel keys: `no_op`, `slug_redacted` (these are RPC control
  signals, not audit data).
- Reject keys from the globally-forbidden list (event-metadata
  allow-list §3): `price`, `address_text`, `area_id`, area names,
  `owner_contact_id`, owner names/phones/emails, `title`, raw row
  payloads, diffs, before/after pairs.
- Trim string values; truncate `reason`-style strings to 200 chars and
  scrub `@`, `+digits`, 6+ consecutive digits (already done at DB layer
  for `customer.*` analogues — replicate at TS layer for symmetry).

---

## 5. Error mapping (`gate4b-errors.server.ts` ↔ `gate4b-ui-errors.ts`)

`gate4b-errors.server.ts` extracts the `gate4b.<code>` prefix from PG
exceptions and maps to a UI code consumed by `gate4b-ui-errors.ts`.
Unknown codes map to `unknown` and surface a generic toast; this is
the only path that surfaces an untranslated string, and it logs the
raw code to the server-side audit log only (never to the browser).

| `gate4b.*` code                  | UI code (TS enum)         | i18n key (Turkish)             | UX surface |
|----------------------------------|---------------------------|--------------------------------|------------|
| `not_workspace_member`           | `NOT_WORKSPACE_MEMBER`    | `prop.error.not_workspace_member` | toast      |
| `workspace_required`             | `WORKSPACE_REQUIRED`      | `prop.error.workspace_required`   | toast      |
| `title_required`                 | `TITLE_REQUIRED`          | `prop.error.title_required`       | inline (`title`) |
| `title_too_long`                 | `TITLE_TOO_LONG`          | `prop.error.title_too_long`       | inline (`title`) |
| `op_type_required`               | `OP_TYPE_REQUIRED`        | `prop.error.op_type_required`     | inline (`op_type`) |
| `currency_required`              | `CURRENCY_REQUIRED`       | `prop.error.currency_required`    | inline (`currency_code`) |
| `status_unknown`                 | `STATUS_UNKNOWN`          | `prop.error.status_unknown`       | inline (`status_slug`) |
| `status_default_missing`         | `STATUS_DEFAULT_MISSING`  | `prop.error.status_default_missing` | toast      |
| `owner_contact_not_found`        | `OWNER_CONTACT_NOT_FOUND` | `prop.error.owner_contact_not_found` | inline (`owner_contact_id`) |
| `owner_contact_wrong_workspace`  | `OWNER_CONTACT_WRONG_WORKSPACE` | `prop.error.owner_contact_wrong_workspace` | inline (`owner_contact_id`) |
| `owner_contact_trashed`          | `OWNER_CONTACT_TRASHED`   | `prop.error.owner_contact_trashed` | inline (`owner_contact_id`) |
| `area_unknown`                   | `AREA_UNKNOWN`            | `prop.error.area_unknown`         | inline (`area_id`) |
| `area_inactive`                  | `AREA_INACTIVE`           | `prop.error.area_inactive`        | inline (`area_id`) |
| `helper_signature_drift`         | `HELPER_SIGNATURE_DRIFT`  | `prop.error.helper_signature_drift` | toast (operator) |
| `table_missing`                  | `TABLE_MISSING`           | `prop.error.table_missing`        | toast (operator) |
| `price_negative`                 | `PRICE_NEGATIVE`          | `prop.error.price_negative`       | inline (`price`) |
| `gross_sqm_negative`             | `GROSS_SQM_NEGATIVE`      | `prop.error.gross_sqm_negative`   | inline (`gross_sqm`) |
| `net_sqm_negative`               | `NET_SQM_NEGATIVE`        | `prop.error.net_sqm_negative`     | inline (`net_sqm`) |
| `net_gt_gross`                   | `NET_GT_GROSS`            | `prop.error.net_gt_gross`         | inline (`net_sqm`) |
| `total_floors_negative`          | `TOTAL_FLOORS_NEGATIVE`   | `prop.error.total_floors_negative`| inline (`total_floors`) |
| `floor_gt_total`                 | `FLOOR_GT_TOTAL`          | `prop.error.floor_gt_total`       | inline (`floor`) |
| `floor_label_too_long`           | `FLOOR_LABEL_TOO_LONG`    | `prop.error.floor_label_too_long` | inline (`floor_label`) |
| `property_required`              | `PROPERTY_REQUIRED`       | `prop.error.property_required`    | toast      |
| `property_not_found`             | `PROPERTY_NOT_FOUND`      | `prop.error.property_not_found`   | toast / 404|
| `property_in_trash`              | `PROPERTY_IN_TRASH`       | `prop.error.property_in_trash`    | toast      |
| `property_already_trashed`       | `PROPERTY_ALREADY_TRASHED`| `prop.error.property_already_trashed` | toast      |
| `property_not_trashed`           | `PROPERTY_NOT_TRASHED`    | `prop.error.property_not_trashed` | toast      |
| `not_owner`                      | `NOT_OWNER`               | `prop.error.not_owner`            | toast      |
| `visibility_required`            | `VISIBILITY_REQUIRED`     | `prop.error.visibility_required`  | toast      |
| `trash_reason_required`          | `TRASH_REASON_REQUIRED`   | `prop.error.trash_reason_required`| toast      |
| `update_field_invalid`           | `UPDATE_FIELD_INVALID`    | `prop.error.update_field_invalid` | toast      |
| `helper_missing`                 | `HELPER_MISSING`          | `prop.error.helper_missing`       | toast (operator) |

---

## 6. Hard contracts (server-fn layer)

- **No client direct writes.** The TS server functions are the ONLY
  writers. Browser code MUST NOT call `supabase.from('properties')
  .insert/.update/.delete`. Static test `gate4b-static.test.ts` will
  scan `src/` for these patterns.
- **No app_events insert in SQL.** Asserted by RPC pack invariant
  `gate4b.invariant_app_events_in_core` / `_in_wrapper`.
- **All metadata building happens server-side**, not client-side. UI
  never constructs an `app_events` row.
- **Browser bundle MUST NOT contain `properties.server.ts`** — enforced
  by the existing import-boundary test (`gate4b-static.test.ts`
  extends `import-boundary.test.ts`).
- **`address_text` never reaches `app_events`**; it is also omitted
  from the `default_list` DTO. Detail view DTOs may include it,
  rendered only on owner-private context.
- **Currency default `TRY`** in UI; selector still allows other valid
  `public.currency_code` enum values.
- **i18n only** for user-visible copy (mem://index Core rule).

---

## 7. UI surface (planned, not built)

- Route `/_authenticated/properties/index` — list (server-loaded via
  `useServerFn(getProperties).useQuery`).
- Create dialog wired to `createProperty` serverFn.
- Detail panel wired to `setStatus`, `update`, `trash`, `restore`.
- `set_visibility` exposed via RPC but **NOT** surfaced in UI (visibility
  always sent as `private`).

Each serverFn lives in `src/lib/properties.functions.ts` and is the
canonical call site from React components. No component imports
`properties.server.ts` directly.

---

End of Gate 4B server-function contracts (review only). No TS authored
by this file.

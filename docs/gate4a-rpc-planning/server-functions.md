# Gate 4A — server function plan (REVIEW ONLY, v2)

Pattern matches Gate 3 (`src/lib/contacts.functions.ts` →
`contacts.server.ts`).

> No implementation in this PR. Plan only.

## Hard rule: actor source

**Server functions never accept or forward a client-supplied
`_actor_user_id`.** `_actor_user_id` is always taken from
`requireSupabaseAuth` middleware's `context.userId`. The Zod input schema
for every `.functions.ts` wrapper:

- MUST NOT declare a `_actor_user_id` or `actor_user_id` or `userId` field;
- MUST NOT accept `owner_user_id` or `created_by` or any other actor-like
  field;
- MUST be enforced by a static test (`gate4a-static.test.ts`) that greps
  every Zod schema in `customer-requests.schemas.ts` for actor-like keys
  and fails the suite on any match.

The server handler in `customer-requests.server.ts` accepts
`actorUserId` as a TS argument, passed in **only** from the server fn
handler from `context.userId`. The handler never reads it from the parsed
input.

## Files (planned, not yet created)

| File | Purpose | Client-importable? |
|---|---|---|
| `src/lib/customer-requests.schemas.ts` | Zod schemas (no actor field). | yes |
| `src/lib/customer-requests.functions.ts` | `createServerFn` wrappers, one per RPC. | yes (RPC stubs in client bundle) |
| `src/lib/customer-requests.server.ts` | `supabaseAdmin.rpc(...)` calls, error mapper integration. Import-protected. | no |
| `src/lib/gate4a-errors.server.ts` | Typed error mapping for `gate4a.*` codes. | no |
| `src/lib/gate4a-ui-errors.ts` | UI-facing error code → i18n key map. | yes |
| `src/lib/tests/gate4a-static.test.ts` | Lint/contract tests (no DB). | yes |
| `src/lib/tests/gate4a-sanitize.test.ts` | Metadata allow-list / changed-fields filter unit tests. | yes |
| `src/lib/tests/gate4a-runtime.test.ts` | DB integration (later, after implementation). | no |

## Zod schemas (high level, narrow-typed)

```ts
// customer-requests.schemas.ts
export const visibilityZ = z.enum(['private','workspace']);
export const opTypeZ     = z.enum([/* op_type enum values from DB */]);
export const currencyZ   = z.enum([/* currency_code enum values from DB */]);
export const trashReasonZ= z.enum([/* trash_reason enum values */]);

// approved status slugs (event-metadata allow-list as well)
export const statusSlugZ = z.enum(['open','paused','fulfilled','cancelled']);

export const requestCreateZ = z.object({
  customer_id:   z.string().uuid(),
  op_type:       opTypeZ,
  currency_code: currencyZ,
  visibility:    visibilityZ.optional(),
  budget_min:    z.number().nonnegative().optional(),
  budget_max:    z.number().nonnegative().optional(),
  min_gross_sqm: z.number().int().nonnegative().optional(),
  max_gross_sqm: z.number().int().nonnegative().optional(),
}).superRefine(/* range checks */);

export const requestUpdateZ = z.object({
  request_id:    z.string().uuid(),
  op_type:       opTypeZ.optional(),
  currency_code: currencyZ.optional(),
  budget_min:    z.number().nonnegative().nullable().optional(),
  budget_max:    z.number().nonnegative().nullable().optional(),
  min_gross_sqm: z.number().int().nonnegative().nullable().optional(),
  max_gross_sqm: z.number().int().nonnegative().nullable().optional(),
  clear_fields:  z.array(z.enum(['budget_min','budget_max','min_gross_sqm','max_gross_sqm'])).default([]),
});

export const setVisibilityZ = z.object({
  request_id:    z.string().uuid(),
  to_visibility: visibilityZ,
});

export const setStatusZ = z.object({
  request_id:    z.string().uuid(),
  to_status_slug: statusSlugZ,  // restrict at the schema layer too
});

export const trashRequestZ   = z.object({ request_id: z.string().uuid(), reason: trashReasonZ });
export const restoreRequestZ = z.object({ request_id: z.string().uuid() });

export const setAreasZ = z.object({
  request_id: z.string().uuid(),
  preferred:  z.array(z.object({
    area_id: z.string().uuid(),
    weight:  z.number().int().min(0).max(100).optional(),  // 0..100 only
  })).max(64),
  excluded:   z.array(z.string().uuid()).max(64),
});

export const setFeaturesZ = z.object({
  request_id: z.string().uuid(),
  required:   z.array(z.string().uuid()).max(64),
  excluded:   z.array(z.string().uuid()).max(64),
});

export const setVocabZ = z.object({
  request_id: z.string().uuid(),
  term_ids:   z.array(z.string().uuid()).max(32),
});

export const defaultListZ = z.object({
  workspace_id: z.string().uuid(),
  limit:        z.number().int().min(1).max(200).default(50),
  offset:       z.number().int().min(0).default(0),
});
```

None of the schemas have an actor-like field. Bounded array sizes prevent
DoS via huge payloads.

## Server fn shape (canonical)

```ts
// customer-requests.functions.ts
import { createServerFn } from '@tanstack/react-start';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import { setAreasZ } from './customer-requests.schemas';

export const setAreasFn = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => setAreasZ.parse(input))
  .handler(async ({ data, context }) => {
    const { setAreas } = await import('./customer-requests.server');
    // actorUserId is bound from auth context, NEVER from `data`.
    return setAreas({ actorUserId: context.userId, ...data });
  });
```

Dynamic import of `./customer-requests.server` inside `.handler()` keeps
the service-role client out of the client bundle.

## Server handler shape (canonical)

```ts
// customer-requests.server.ts
import { supabaseAdmin } from '@/integrations/supabase/client.server';
import { recordEventBestEffort } from './app-events.server';
import { mapGate4aRpcError } from './gate4a-errors.server';

export async function setAreas({
  actorUserId, request_id, preferred, excluded,
}: {
  actorUserId: string; request_id: string;
  preferred: Array<{ area_id: string; weight?: number }>;
  excluded: string[];
}) {
  // Exactly ONE SQL call. No supabaseAdmin.from('customer_request_*') anywhere.
  const { data, error } = await supabaseAdmin.rpc(
    'server_gate4a_request_set_areas',
    { _actor_user_id: actorUserId, _request_id: request_id,
      _preferred: preferred, _excluded: excluded },
  );
  if (error) throw mapGate4aRpcError(error);

  // DTO already carries event_type, subject_type, subject_id, metadata,
  // workspace_id, customer_id — PII-safe by construction.
  await recordEventBestEffort({
    event_type:   data.event_type,
    workspace_id: data.workspace_id,
    actor_user_id: actorUserId,
    subject_type: data.subject_type,
    subject_id:   data.subject_id,
    metadata:     data.metadata,
  });
  return { request_id, counts: data.metadata };
}
```

Rules enforced by static tests (`gate4a-static.test.ts`):

- Each server handler issues **exactly one** `supabaseAdmin.rpc(...)` call.
- No `supabaseAdmin.from('customer_requests'|'customer_request_*')`
  anywhere — neither in `.functions.ts`, `.server.ts`, nor in any
  client-importable file.
- No `auth.uid()` reference in any planned RPC body or helper (grep over
  the eventual SQL migration is a separate Gate 4A test once we write
  it).
- No `public.current_user_*` helper called inside `server_gate4a_*` or
  `_internal_gate4a_*`.
- `actorUserId` always sourced from `context.userId`; no schema accepts
  an actor field (per "Hard rule" above).

## Best-effort event

Audit emit is a **separate** `INSERT` via `recordEventBestEffort` (Gate 3
parity). If `metadata.no_op === true` (set_visibility no-op), the helper
SKIPS the insert. Failure to insert audit does not roll back the
mutation; warning logged.

## Error mapper

```ts
// gate4a-errors.server.ts
const KNOWN = new Set([
  'gate4a.customer_not_found','gate4a.customer_in_trash',
  'gate4a.not_workspace_member','gate4a.not_owner',
  'gate4a.request_not_found','gate4a.request_in_trash',
  'gate4a.request_already_trashed','gate4a.request_not_trashed',
  'gate4a.status_seed_missing','gate4a.status_invalid_slug','gate4a.status_deprecated',
  'gate4a.area_not_found','gate4a.area_deleted','gate4a.area_weight_out_of_range','gate4a.areas_overlap',
  'gate4a.feature_not_found','gate4a.feature_deprecated','gate4a.features_overlap',
  'gate4a.vocab_not_found','gate4a.vocab_wrong_category','gate4a.vocab_deprecated',
  'gate4a.budget_range_invalid','gate4a.sqm_range_invalid',
]);
export function mapGate4aRpcError(err: { code?: string; message?: string }) {
  const m = /^(gate4a\.[a-z_]+)/.exec(err.message ?? '');
  const code = m && KNOWN.has(m[1]) ? m[1] : 'gate4a.internal_error';
  return Object.assign(new Error(code), { gate4aCode: code });
}
```

## File boundary

- `customer-requests.server.ts` imports `client.server.ts` (service role);
  blocked from the client bundle by `**/*.server.*` import protection.
- `customer-requests.functions.ts` dynamically imports
  `./customer-requests.server` inside handlers; never statically imports
  `client.server.ts`.
- `src/lib/tests/import-boundary.test.ts` extended accordingly.

## `attachSupabaseAuth` invariant

No `src/start.ts` change needed. Existing `attachSupabaseAuth` global
middleware already attaches the user's bearer token; `requireSupabaseAuth`
on each new fn provides `context.userId`, which is the single source of
`_actor_user_id`.

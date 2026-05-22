# Gate 4A — server function plan (REVIEW ONLY)

Pattern matches Gate 3 (`src/lib/contacts.functions.ts` → `contacts.server.ts`).

> No implementation in this PR. Plan only.

## Files (planned, not yet created)

| File | Purpose | Client-importable? |
|---|---|---|
| `src/lib/customer-requests.schemas.ts` | Zod schemas shared by client + server fn. | yes |
| `src/lib/customer-requests.functions.ts` | `createServerFn` wrappers, one per RPC + `list`. | yes (RPC stubs in client bundle) |
| `src/lib/customer-requests.server.ts` | `supabaseAdmin.rpc(...)` calls, error mapper, list helper. Import-protected. | no |
| `src/lib/gate4a-errors.server.ts` | Typed error mapping for `gate4a.*` codes. | no |
| `src/lib/gate4a-ui-errors.ts` | UI-facing error code → i18n key map (no PII). | yes |
| `src/lib/tests/gate4a-static.test.ts` | Lint/contract tests (no DB). | yes |
| `src/lib/tests/gate4a-sanitize.test.ts` | Metadata allow-list / changed-fields filter unit tests. | yes |
| `src/lib/tests/gate4a-runtime.test.ts` | DB integration (later, after implementation). | no |

## Zod schemas (high level)

```ts
// customer-requests.schemas.ts
export const visibilityZ = z.enum(['private','workspace']);
export const opTypeZ = z.enum([/* op_type enum values from DB */]);
export const currencyZ = z.enum([/* currency_code enum values from DB */]);
export const trashReasonZ = z.enum([/* trash_reason enum values */]);

export const requestCreateZ = z.object({
  customer_id: z.string().uuid(),
  op_type: opTypeZ,
  currency_code: currencyZ,
  visibility: visibilityZ.optional(),
  budget_min: z.number().nonnegative().optional(),
  budget_max: z.number().nonnegative().optional(),
  min_gross_sqm: z.number().int().nonnegative().optional(),
  max_gross_sqm: z.number().int().nonnegative().optional(),
}).superRefine((v, ctx) => {
  if (v.budget_min != null && v.budget_max != null && v.budget_min > v.budget_max)
    ctx.addIssue({ code: 'custom', message: 'gate4a.budget_range_invalid', path: ['budget_max'] });
  if (v.min_gross_sqm != null && v.max_gross_sqm != null && v.min_gross_sqm > v.max_gross_sqm)
    ctx.addIssue({ code: 'custom', message: 'gate4a.sqm_range_invalid', path: ['max_gross_sqm'] });
});

export const requestUpdateZ = requestCreateZ.partial().omit({ customer_id: true });

export const setAreasZ = z.object({
  request_id: z.string().uuid(),
  preferred: z.array(z.object({
    area_id: z.string().uuid(),
    weight: z.number().int().min(-32768).max(32767).optional(),
  })).max(64),
  excluded: z.array(z.string().uuid()).max(64),
});

export const setFeaturesZ = z.object({
  request_id: z.string().uuid(),
  required: z.array(z.string().uuid()).max(64),
  excluded: z.array(z.string().uuid()).max(64),
});

export const setVocabZ = z.object({
  request_id: z.string().uuid(),
  term_ids: z.array(z.string().uuid()).max(32),
});

// + visibility / status / trash / restore single-arg schemas
```

Bounded array sizes prevent DoS via huge payloads (input-validation rules).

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
    return setAreas({ actorUserId: context.userId, ...data });
  });
```

Dynamic import of `./customer-requests.server` inside `.handler()` keeps the
service-role client out of the client bundle. (`*.server.ts` is also blocked
by import protection.)

## Server handler shape (canonical)

```ts
// customer-requests.server.ts
import { supabaseAdmin } from '@/integrations/supabase/client.server';
import { recordEventBestEffort } from './app-events.server';
import { mapGate4aRpcError } from './gate4a-errors.server';

export async function setAreas({
  actorUserId, request_id, preferred, excluded,
}: { actorUserId: string; request_id: string; preferred: Array<{area_id:string;weight?:number}>; excluded: string[] }) {
  const { data, error } = await supabaseAdmin.rpc('server_gate4a_request_set_areas', {
    _actor_user_id: actorUserId,
    _request_id: request_id,
    _preferred: preferred,
    _excluded: excluded,
  });
  if (error) throw mapGate4aRpcError(error);
  await recordEventBestEffort({
    event_type: 'customer_request.areas_set',
    workspace_id: data.workspace_id ?? null,   // returned by RPC
    actor_user_id: actorUserId,
    subject_type: 'customer_request',
    subject_id: request_id,
    metadata: {
      preferred_count: data.counts.preferred,
      excluded_count: data.counts.excluded,
    },
  });
  return { request_id, counts: data.counts };
}
```

- Exactly **one** SQL call per mutation (`supabaseAdmin.rpc(...)`).
- Audit event is a **separate** insert via `recordEventBestEffort` (Gate 3
  pattern); failure to insert audit does not roll back the mutation, but is
  logged.
- No `supabaseAdmin.from('customer_requests')...` calls anywhere in
  client-importable code. The static test (`gate4a-static.test.ts`) greps
  for that pattern and fails.

## Error mapper

```ts
// gate4a-errors.server.ts
const KNOWN = new Set([
  'gate4a.customer_not_found','gate4a.customer_in_trash',
  'gate4a.not_workspace_member','gate4a.not_owner',
  'gate4a.request_not_found','gate4a.request_in_trash',
  'gate4a.request_already_trashed','gate4a.request_not_trashed',
  'gate4a.status_seed_missing','gate4a.status_invalid_slug','gate4a.status_deprecated',
  'gate4a.area_not_found','gate4a.area_deleted','gate4a.areas_overlap',
  'gate4a.feature_not_found','gate4a.feature_deprecated','gate4a.features_overlap',
  'gate4a.vocab_not_found','gate4a.vocab_wrong_category','gate4a.vocab_deprecated',
  'gate4a.budget_range_invalid','gate4a.sqm_range_invalid',
]);
export function mapGate4aRpcError(err: { code?: string; message?: string }) {
  const m = /^(gate4a\.[a-z_]+)/.exec(err.message ?? '');
  const code = m && KNOWN.has(m[1]) ? m[1] : 'gate4a.internal_error';
  // Never leak err.message verbatim to the client.
  return Object.assign(new Error(code), { gate4aCode: code });
}
```

The server fn throws this typed error. The route's `errorComponent` (or a
toast helper) maps `gate4aCode` to a localized message via
`gate4a-ui-errors.ts`. Raw Postgres messages are never reflected to UI.

## File boundary (matches Gate 3)

- `customer-requests.server.ts` must:
  - import `client.server.ts` (service role).
  - never be imported from anything reachable from `src/router.tsx`.
  - be matched by import protection (`**/*.server.*`).
- `customer-requests.functions.ts` must:
  - dynamically import `./customer-requests.server` inside handlers.
  - never statically import `client.server.ts`.

The existing `src/lib/tests/import-boundary.test.ts` will be extended with
`customer-requests.functions.ts` checks.

## `attachSupabaseAuth` invariant

Adding Gate 4A server fns does not change `src/start.ts`. Existing
`attachSupabaseAuth` global middleware already attaches the user's bearer
token; `requireSupabaseAuth` on each new fn provides `context.userId`.

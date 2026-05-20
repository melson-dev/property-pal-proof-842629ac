# Gate 2B — Server Function Implementation Plan (REVIEW-ONLY)

Status: **NOT IMPLEMENTED**. This document is the implementation contract for
the Gate 2 server-function layer. Nothing in this plan touches UI, business
CRM tables, billing, AI, PDF generation, admin/support surfaces, or any
final-bucket promotion. The DB baseline (Gate 2A) is already applied.

Implements the contracts staged in `docs/gate2-server-functions/`. This file
adds file paths, exact code shapes, auth checks, failure matrices, event
allow-list, rate-limit usage, and the runtime test plan that was blocked on
the missing implementation in Gate 2A.

---

## 1. File plan

All new files are server-only or `.functions.ts`. No component/hook/loader/
shared module ever imports the service-role client.

```
src/lib/
├── storage.functions.ts                    # createServerFn entry points (client-safe import surface)
├── storage.server.ts                       # SERVER-ONLY: handler bodies, admin client usage
├── storage.schemas.ts                      # zod schemas shared between client and server (no secrets)
├── app-events.server.ts                    # SERVER-ONLY: recordEvent() + metadata allow-list
├── rate-limit.server.ts                    # SERVER-ONLY: thin wrapper around public.server_consume_rate_limit
└── storage.constants.ts                    # bucket id literal, MIME allow-list, size caps, key prefix

src/routes/api/public/cron/
└── cleanup-temp-uploads.ts                 # TanStack server route, HMAC-verified
```

### Import boundary rules (enforced)

- `storage.functions.ts` MUST NOT:
  - import `@/integrations/supabase/client.server` (service-role client) —
    directly or transitively at module scope.
  - import any `*.server.ts` module at module scope.
  - re-export anything from any `*.server.ts` module.
  - use `export * from ...` (any source) — wildcard re-exports are banned
    because they defeat Vite's splitter and can transitively leak server-only
    bindings.
- `storage.functions.ts` SHOULD use **dynamic** `await import('./storage.server')`
  **inside** each `createServerFn(...).handler(async () => { ... })` body
  whenever the TanStack Start splitter supports it, to minimize the surface
  area through which a server-only module could leak into the client bundle.
  If the dynamic-import form is incompatible with `createServerFn`'s
  transform, fall back to a top-level `import` of `./storage.server` and
  rely on the splitter to stub it — but this is the second choice, not the
  default.
- `*.functions.ts` files: contain ONLY `createServerFn(...)` declarations and
  their imports. No plain helpers, no constants, no re-exports.
- `*.server.ts` files: hard-blocked from client bundles by the
  TanStack/Vite import protector. The service-role client
  (`@/integrations/supabase/client.server`) is imported **only** here.
- `storage.schemas.ts`, `storage.constants.ts`: client-safe (no secrets, no
  service-role import). Re-used by both server functions and any future
  client UI (Gate 3+).
- Components/hooks/loaders MUST NOT import any `*.server.ts` directly. They
  call `useServerFn(...)` on the exported server fn instead.
- Cron route lives at `src/routes/api/public/cron/cleanup-temp-uploads.ts`
  per the `/api/public/*` external-caller convention. It does NOT use
  `requireSupabaseAuth`. HMAC verification (and the `CRON_HMAC_SECRET`
  presence check) is the only gate.

---

## 2. Shared modules

### 2.1 `storage.constants.ts`

```ts
export const TEMP_BUCKET = 'temp-uploads' as const;
export const TEMP_MIME_ALLOW = [
  'image/jpeg','image/png','image/webp','image/heic','image/heif',
  'application/pdf',
] as const;
export const TEMP_MAX_BYTES = 25 * 1024 * 1024;       // matches bucket cap
export const TEMP_KEY_PREFIX = 'workspace/';           // path parser anchor
export const INTENT_TTL_SECONDS = 900;                 // 15 min app-level TTL
export const SIGNED_READ_TTL_DEFAULT = 300;            // 5 min default
export const SIGNED_READ_TTL_MAX = 3600;               // 1 hour cap
export const VALIDATED_TTL_HOURS = 24;                 // cleanup horizon
```

The bucket literal is **compile-time**. No input ever overrides it.

### 2.2 `storage.schemas.ts` (zod)

```ts
import { z } from 'zod';
import { TEMP_MIME_ALLOW, TEMP_MAX_BYTES } from './storage.constants';

export const UploadInitInput = z.object({
  target_kind: z.literal('workspace_temp_upload'),
  target_payload: z.object({ workspace_id: z.string().uuid() }).strict(),
  mime: z.enum(TEMP_MIME_ALLOW),
  size_bytes: z.number().int().positive().max(TEMP_MAX_BYTES),
}).strict();

export const SignedReadUrlInput = z.object({
  bucket: z.enum(['property-photos','generated-documents','temp-uploads']),
  object_key: z.string().min(1).max(1024),
  ttl_seconds: z.number().int().positive().max(3600).optional(),
}).strict();

export const TempKeyInput = z.object({
  temp_object_key: z.string().min(1).max(1024),
}).strict();
```

`.strict()` rejects unknown keys — defense against payload smuggling.

### 2.3 `app-events.server.ts` — recordEvent helpers

Two helpers. Use the **strict** variant whenever the success of the user-facing
operation hands back a **bearer credential** (a signed Storage URL). Use the
**best-effort** variant for non-bearer lifecycle events where audit failure
must not roll back the user action.

```ts
// SERVER-ONLY. Imports supabaseAdmin.
type EventType =
  | 'storage.upload_init'
  | 'storage.signed_url_issued'
  | 'storage.upload_validated'
  | 'storage.delete'
  | 'storage.cleanup_temp';

const METADATA_ALLOWLIST: Record<EventType, ReadonlyArray<string>> = {
  'storage.upload_init':       ['bucket_id','object_key','expected_mime','expected_size_bytes'],
  'storage.signed_url_issued': ['bucket_id','object_key','ttl_seconds'],
  'storage.upload_validated':  ['bucket_id','object_key','size','mime'],
  'storage.delete':            ['bucket_id','object_key'],
  'storage.cleanup_temp':      ['deleted_objects','expired_intents','validated_reaped'],
};

type RecordEventArgs = {
  event_type: EventType;
  workspace_id: string | null;
  actor_user_id: string | null;
  subject_type?: string | null;
  subject_id?: string | null;
  metadata?: Record<string, unknown>;
};

function buildRow(args: RecordEventArgs) {
  const allowed = METADATA_ALLOWLIST[args.event_type];
  const filtered: Record<string, unknown> = {};
  for (const k of allowed) {
    if (args.metadata && k in args.metadata) filtered[k] = args.metadata[k];
  }
  // CRITICAL: never include `signed_url`, `url`, `token`, `authorization`,
  //           `ip`, `user_agent_raw`, or anything not on the allow-list.
  return {
    event_type: args.event_type,
    workspace_id: args.workspace_id,
    actor_user_id: args.actor_user_id,
    subject_type: args.subject_type ?? null,
    subject_id: args.subject_id ?? null,
    metadata: filtered,
  };
}

/**
 * STRICT: throws on insert failure. Caller MUST treat the throw as a hard
 * failure of the surrounding operation. Use ONLY for operations whose
 * success returns a bearer credential (signed Storage URL).
 *
 * Failure contract for callers:
 *   - do NOT return the bearer credential to the client
 *   - perform any compensating cleanup (delete intent row / remove object)
 *     BEFORE returning
 *   - return a generic `500` envelope. Never leak the underlying error.
 */
export async function recordEventStrict(args: RecordEventArgs): Promise<void> {
  const { error } = await supabaseAdmin.from('app_events').insert(buildRow(args));
  if (error) throw new Error(`audit_insert_failed: ${args.event_type}`);
}

/**
 * BEST-EFFORT: never throws. Use for non-bearer lifecycle events where the
 * user-facing operation has already completed and rolling it back would do
 * more harm than the missing audit row.
 */
export async function recordEventBestEffort(args: RecordEventArgs): Promise<void> {
  try {
    const { error } = await supabaseAdmin.from('app_events').insert(buildRow(args));
    if (error) console.error('[audit] best-effort insert failed', args.event_type, error.message);
  } catch (e) {
    console.error('[audit] best-effort insert threw', args.event_type, e);
  }
}
```

**Variant assignment (binding):**

| event_type | helper | reason |
|---|---|---|
| `storage.upload_init`       | `recordEventStrict`     | response carries a signed **upload** URL (bearer) |
| `storage.signed_url_issued` | `recordEventStrict`     | response carries a signed **read** URL (bearer) |
| `storage.upload_validated`  | `recordEventBestEffort` | no credential returned |
| `storage.delete`            | `recordEventBestEffort` | no credential returned |
| `storage.cleanup_temp`      | `recordEventBestEffort` | server-internal, no credential |

Audit failure for bearer-issuing operations MUST prevent the credential from
leaving the server. See §3.1 and §3.2 for the compensating-action contract.

### 2.4 `rate-limit.server.ts`

```ts
// SERVER-ONLY. Service-role-only RPC wrapper.
type RateKey =
  | 'storage.signed_url.read'
  | 'storage.signed_url.write'
  | 'storage.upload_init';

const LIMITS: Record<RateKey, { limit: number; window_seconds: number }> = {
  'storage.upload_init':       { limit: 200, window_seconds: 3600 },
  'storage.signed_url.read':   { limit: 600, window_seconds: 3600 },
  'storage.signed_url.write':  { limit: 200, window_seconds: 3600 }, // reserved
};

export async function consumeRateLimit(workspace_id: string, key: RateKey): Promise<boolean> {
  const cfg = LIMITS[key];
  const { data, error } = await supabaseAdmin.rpc('server_consume_rate_limit', {
    _ws: workspace_id, _key: key,
    _limit: cfg.limit, _window_seconds: cfg.window_seconds,
  });
  if (error) throw new Error(`rate_limit_check_failed: ${error.message}`);
  return data === true;
}
```

Only the three approved keys exist in the wrapper. The DB function itself
also rejects unknown keys (defense in depth).

---

## 3. Server functions — function-by-function contract

All functions are `createServerFn({ method: 'POST' })` with
`requireSupabaseAuth` middleware (except the cron route). All return plain
DTOs. All errors thrown to the client are generic `{ code, message }` shapes
— no raw provider errors, no signed URLs, no intent IDs leak in messages.

### 3.1 `storage.uploadInit`

**File:** `src/lib/storage.functions.ts` → calls into `storage.server.ts::handleUploadInit`.

**Input:** `UploadInitInput`.

**Auth checks (in order):**
1. zod parse → `400 invalid_input`.
2. `requireSupabaseAuth` populates `context.userId`, `context.supabase`.
3. `current_user_has_min_workspace_role(workspace_id, 'agent')` via
   `context.supabase` (RLS-scoped). False → `403 forbidden`.
4. `consumeRateLimit(workspace_id, 'storage.upload_init')` → false → `429 rate_limited`.

**Side effects (strict order):**
5. Mint key: `workspace/{workspace_id}/uploads/{userId}/{nanoid(21)}.{ext}`.
   `ext` derived from `mime` via a fixed map (no input echo).
6. INSERT `storage_upload_intents` (supabaseAdmin) with:
   - `id = default` (extensions.gen_random_uuid)
   - `workspace_id`, `actor_user_id = userId`
   - `temp_bucket_id = 'temp-uploads'`
   - `target_kind = 'workspace_temp_upload'`
   - `temp_object_key = <minted>`
   - `expected_mime`, `expected_size_bytes`
   - `status = 'initialized'`
   - `app_expires_at = now() + INTERVAL '900 seconds'`
7. `supabaseAdmin.storage.from('temp-uploads').createSignedUploadUrl(temp_object_key)`.
   Bucket arg is a compile-time literal. Hold the URL in a local; **do NOT
   return it yet**.
8. `recordEventStrict('storage.upload_init', { bucket_id, object_key, expected_mime, expected_size_bytes })`.
   **URL not logged.** If this throws:
   - DELETE the `storage_upload_intents` row just created (by `id`).
   - Best-effort `supabaseAdmin.storage.from('temp-uploads').remove([key])`
     (the object likely does not exist yet, but the signed upload URL is now
     uncovenanted — defense in depth).
   - Return a generic `500 { code: 'internal_error' }`. Do **not** return
     `signed_upload_url`.
9. Only after the strict audit row is committed, return the response DTO.

**Output:**
```ts
{ temp_bucket_id: 'temp-uploads',
  temp_object_key: string,
  signed_upload_url: string,
  expires_at_app: string,        // ISO
  expires_at_provider: string,   // ISO informational
  max_bytes: number }
```

**Failure matrix:**
| Cause | HTTP | Event | Compensating action |
|---|---|---|---|
| zod fail | 400 | none | — |
| not agent | 403 | none | — |
| disallowed MIME / oversize | 400 (zod) | none | — |
| rate-limited | 429 | none | — |
| intent insert fail | 500 | none | — |
| createSignedUploadUrl fail | 500 | none | intent row deleted before return |
| strict audit insert fail | 500 | none | intent row deleted; URL **never** returned |

---

### 3.2 `storage.signedReadUrl`

**Input:** `SignedReadUrlInput`.

**Auth checks (in order):**
1. zod parse.
2. `requireSupabaseAuth`.
3. `parsed_ws = private._internal_storage_workspace_id(object_key)`.
   NULL → `403`.
4. **Branch by bucket:**
   - **`temp-uploads`** (actor-bound):
     - Load intent by `(temp_bucket_id='temp-uploads', temp_object_key=object_key)`.
       Missing → `403`.
     - Reject if `intent.actor_user_id <> userId` → `403`.
     - Reject unless **all** hold:
       - `parsed_ws = intent.workspace_id`
       - `intent.temp_bucket_id = 'temp-uploads'`
       - `intent.target_kind = 'workspace_temp_upload'`
     - Platform admin shortcut **NOT** honored.
   - **`property-photos` / `generated-documents`** (member-scoped):
     - `current_user_is_workspace_member(parsed_ws)` false → `403`.
     - Platform admin shortcut **NOT** honored (T8/T32 metadata-only).
5. `consumeRateLimit(parsed_ws, 'storage.signed_url.read')` → false → `429`.

**Side effects (strict order):**
6. `supabaseAdmin.storage.from(bucket).createSignedUrl(object_key, ttl)`,
   `ttl = clamp(input.ttl_seconds ?? 300, 1, 3600)`. Hold the URL in a local;
   **do NOT return it yet**.
7. `recordEventStrict('storage.signed_url_issued', { bucket_id, object_key, ttl_seconds })`.
   **URL never logged.** If this throws, return a generic `500 { code: 'internal_error' }`
   and do **not** return the signed read URL. (No compensating cleanup is
   needed for a read URL — the credential simply never leaves the server.)
8. Only after the strict audit row is committed, return the response DTO.

**Output:** `{ url: string, expires_at: string }`.

**Failure matrix:**
| Cause | HTTP | Event | Notes |
|---|---|---|---|
| any auth/rate check | 4xx | none | per branches above |
| createSignedUrl fail | 500 | none | URL never returned |
| strict audit insert fail | 500 | none | URL **never** returned to client |

---

### 3.3 `storage.commitUpload` (alias `storage.validateUpload`)

Two `createServerFn` exports invoking the same handler.

**Input:** `TempKeyInput`.

**Auth checks:**
1. zod.
2. `requireSupabaseAuth`.
3. Load intent by `temp_object_key`. Missing → `403`.
4. Reject if `intent.status <> 'initialized'` → `409 invalid_state`.
5. **Intent/path consistency triple** — reject (403) unless all hold:
   - `parsed_ws(temp_object_key) = intent.workspace_id`
   - `intent.temp_bucket_id = 'temp-uploads'`
   - `intent.target_kind = 'workspace_temp_upload'`
6. Reject if `intent.actor_user_id <> userId` → `403` (cross-actor block).
7. Reject if `intent.app_expires_at < now()`:
   - update intent → `status='expired'`, `failure_reason='app_expired'`
   - best-effort `supabaseAdmin.storage.from('temp-uploads').remove([key])`
   - return `410 expired`.
8. Verify caller still has role ≥ `agent` in `intent.workspace_id` → else `403`.

**Validation (object metadata read):**
9. `supabaseAdmin.storage.from('temp-uploads').info(temp_object_key)` is the
   **required** API for reading the uploaded object's `content_type` and
   `size`. Bucket arg is a compile-time literal.
   - `.list()` is **NOT** an acceptable fallback. If the installed
     `@supabase/storage-js` version does not expose `.info()`, implementation
     is **blocked** and must be reported back rather than silently downgraded.
   - A missing object (404 from `.info()`) → intent → `status='failed'`,
     `failure_reason='object_missing'`; return `409 invalid_object`.
10. If `content_type !== intent.expected_mime` (exact) OR
    `size > intent.expected_size_bytes`:
    - `remove([key])`, intent → `status='failed'`, `failure_reason='mime_or_size_mismatch'`.
    - return `409 invalid_object`.
    - **No `storage.upload_validated` event.**

**Success:**
11. Intent → `status='validated'`, `validated_at = now()`.
12. `recordEventBestEffort('storage.upload_validated', { bucket_id, object_key, size, mime })`.

**Output:** `{ ok: true, size: number, mime: string }`. **No `sha256`.**

**Idempotency:** second call on already-`validated` intent → `409 already_validated`,
no second event.

**No promotion:** validated bytes stay in `temp-uploads`. Cleanup reaps after
24h. (Promotion to final buckets is Gate 3+.)

---

### 3.4 `storage.deleteTempUpload`

**Input:** `TempKeyInput`.

**Auth checks:**
1. zod.
2. `requireSupabaseAuth`.
3. `parsed_ws = parser(temp_object_key)`. NULL → `400`.
4. Load intent. Missing → `404`.
5. Intent/path/workspace consistency triple (same as §3.3). Fail → `403`.
6. `intent.actor_user_id <> userId` → `403`. (Same-workspace agents and
   platform admin cannot delete.)
7. Verify caller has role ≥ `agent` in `intent.workspace_id`. (Defensive;
   actor check is primary gate.)

**Side effects:**
8. `supabaseAdmin.storage.from('temp-uploads').remove([temp_object_key])`.
9. If intent was `initialized`, update → `status='expired'`,
   `failure_reason='deleted_by_user'`. Other statuses left as-is.
10. `recordEventBestEffort('storage.delete', { bucket_id: 'temp-uploads', object_key })`.

**Output:** `{ ok: true }`.

Bucket literal is hard-coded. No `deleteObject({ bucket, ... })` generic
function exists in Gate 2.

---

### 3.5 `cleanupTempUploads` (cron route)

**File:** `src/routes/api/public/cron/cleanup-temp-uploads.ts`.

**Auth (fail-closed gate, evaluated in order):**

1. Read `process.env.CRON_HMAC_SECRET` inside the handler.
   - If missing or empty string → **return `503 { code: 'cron_not_configured' }`**.
     Perform **no** cleanup work. **Do not** insert a `storage.cleanup_temp`
     event. This guarantees the route fails closed until the secret is
     provisioned in a follow-up gate.
2. Read header `x-cron-signature` and the raw request body.
   - Compute `expected = hex(hmacSha256(CRON_HMAC_SECRET, raw_body))`.
   - Constant-time compare against the header.
   - Missing or invalid → **`401 { code: 'invalid_signature' }`**. No cleanup
     work, no event.
3. Only after both gates pass does any cleanup logic run.

No `requireSupabaseAuth`. The HMAC + secret-presence gate is the only auth.

> NOTE: `CRON_HMAC_SECRET` will be added via `secrets--add_secret` and the
> pg_cron schedule wired up in a tiny follow-up gate (Gate 2C). Until then
> the route exists, fails closed with `503`, and is unit-tested in isolation
> (with the verifier mocked / the secret stubbed via test env).

**Body:** `{}`. The route does not read any user-supplied parameters.

**Steps (each idempotent, retry-safe):**

1. **Expired `initialized`.** Select rows where
   `status='initialized' AND app_expires_at < now()`. For each:
   - `remove([key])` (404 from Storage treated as success).
   - Update → `status='expired'`, `failure_reason='app_expired'`.
   - Increment `expired_intents`.

2. **Stale `validated`.** Select rows where
   `status='validated' AND validated_at < now() - interval '24 hours'`. For each:
   - `remove([key])`.
   - Update → `status='expired'`, `failure_reason='validated_unclaimed_ttl'`.
   - Increment `validated_reaped`.

3. **Already `expired` / `failed` rows with object still present.** Belt-and-
   suspenders re-reap for the partial-failure case (storage delete succeeded
   but DB update succeeded too — Storage 404 is fine). Bounded scan window:
   `created_at > now() - interval '7 days'` to avoid full table scans.

4. **Orphan objects.** List `temp-uploads` objects with `created_at <
   now() - interval '24 hours'`. For each object with no matching intent
   row → `remove`. Increment `deleted_objects`. Bounded page size.

5. `recordEventBestEffort('storage.cleanup_temp', { deleted_objects, expired_intents, validated_reaped })`
   with `workspace_id = null`, `actor_user_id = null` (platform-admin-visible).

**Output (200):** `{ deleted_objects, expired_intents, validated_reaped }`.

**Failure modes:** any per-row error is logged and counted, never aborts the
batch. Storage 404 = success. Partial DB/Storage divergence is reconciled by
the next run (see §4 of `docs/gate2-server-functions/cleanupTemp.md`).

---

## 4. Exact auth-check summary table

| Function | requireSupabaseAuth | Workspace role check | Actor check | Platform admin? | Rate limit key |
|---|:-:|---|---|:-:|---|
| `uploadInit`        | ✓ | ≥ agent (workspace_id) | n/a | ✗ | `storage.upload_init` |
| `signedReadUrl` (tenant buckets) | ✓ | member(parsed_ws) | n/a | ✗ (denied) | `storage.signed_url.read` |
| `signedReadUrl` (temp-uploads)   | ✓ | (implicit via actor) | actor_user_id = uid | ✗ (denied) | `storage.signed_url.read` |
| `commitUpload`      | ✓ | ≥ agent (intent.ws) | actor_user_id = uid | ✗ | none |
| `deleteTempUpload`  | ✓ | ≥ agent (intent.ws) | actor_user_id = uid | ✗ | none |
| `cleanupTempUploads`| ✗ | n/a — HMAC only | n/a | n/a | none |

Public-assets is rejected by `signedReadUrl` (no signed URL needed — the
bucket is public; clients use the public URL directly).

---

## 5. Event logging behavior

| event_type | allow-listed metadata | workspace_id | actor_user_id |
|---|---|---|---|
| `storage.upload_init`       | bucket_id, object_key, expected_mime, expected_size_bytes | workspace_id from intent | userId |
| `storage.signed_url_issued` | bucket_id, object_key, ttl_seconds | parsed_ws | userId |
| `storage.upload_validated`  | bucket_id, object_key, size, mime | intent.workspace_id | userId |
| `storage.delete`            | bucket_id, object_key | intent.workspace_id | userId |
| `storage.cleanup_temp`      | deleted_objects, expired_intents, validated_reaped | NULL (platform-admin-only visible) | NULL |

Hard rules:
- Signed URLs (read or write) NEVER logged.
- Provider bearer tokens NEVER logged.
- Raw IP / user agent NOT logged in Gate 2 (the columns exist; future gates
  may populate them with hashed values).
- Unknown metadata keys silently dropped by `recordEvent`.

---

## 6. Rate-limit usage

Approved keys (DB and wrapper both enforce):
- `storage.upload_init`: 200/hour/workspace.
- `storage.signed_url.read`: 600/hour/workspace.
- `storage.signed_url.write`: 200/hour/workspace (reserved — not used in 2B
  since `uploadInit` already covers the write path; kept for symmetry).

Failure semantics:
- Rate-limit RPC error → fail closed (return false → 429). Caller never
  proceeds with the storage operation when rate-limit check throws.
- No retries inside the server function.

---

## 7. Runtime test plan (the T-numbers Gate 2A couldn't execute)

### 7.1 Test harness

```
src/lib/__tests__/storage.uploadInit.test.ts
src/lib/__tests__/storage.signedReadUrl.test.ts
src/lib/__tests__/storage.commitUpload.test.ts
src/lib/__tests__/storage.deleteTempUpload.test.ts
src/routes/api/public/cron/__tests__/cleanup-temp-uploads.test.ts
src/lib/__tests__/app-events.recordEvent.test.ts
supabase/tests/gate2/...                         (existing SQL tests)
```

- **Personas** (created via `supabaseAdmin.auth.admin.createUser` in `beforeAll`):
  A (workspace-A agent), A2 (workspace-A agent), B (workspace-B viewer),
  Admin (platform_admins row, non-member of either workspace).
- **Workspaces**: created via direct insert as service-role in setup.
- **Clients**: each test obtains a real session via `signInWithPassword` and
  uses a per-persona `supabase` browser client; server fns are invoked via
  `useServerFn`-style direct calls in a Node test runtime (bun:test or vitest
  with the `attachSupabaseAuth` middleware mocked to inject the persona's
  bearer token).
- **Storage assertions**: a separate `supabaseAdmin` instance reads/lists/
  deletes objects to verify pre/post state.

### 7.2 Tests carried over from Gate 2 spec (now executable)

| # | Surface | Assertion |
|---|---|---|
| T1–T5  | signedReadUrl on tenant buckets | member OK, non-member denied, malformed key denied |
| T6     | uploadInit accepts only `workspace_temp_upload` | other target_kind → 400 |
| T7, T8 | signedReadUrl as platform admin | denied for all tenant buckets |
| T10    | cleanupTemp expired initialized reaped | object + intent gone |
| T11    | uploadInit MIME enforcement | text/plain → 400 |
| T19    | uploadInit non-agent caller | 403 |
| T20–T29| commitUpload state machine | various: missing object → fail+rm, MIME mismatch → fail+rm, size over → fail+rm, success → validated+event |
| T32    | platform admin signedReadUrl denied | (re-asserted) |
| T45    | cleanupTemp idempotent on partial DB failure | rerun reconciles |
| T46    | uploadInit rate limit | 201st call in same hour → 429, no intent |
| T48–T49| uploadInit input rejection | unknown target_kind, missing workspace_id |
| T50–T53| deleteTempUpload | only temp, only actor, status transitions |
| T54    | commitUpload idempotency | second validate on validated intent → 409, no event |
| T55–T56| signedReadUrl temp-uploads happy path | actor OK |
| T58    | commitUpload cross-actor block | A2 cannot validate A's intent |
| T59    | signedReadUrl temp-uploads as A2 for A's intent | 403, no event |
| T60    | deleteTempUpload as A2 for A's object | 403, object intact |
| T61    | signedReadUrl temp-uploads as platform admin | 403 |
| T62    | cleanupTemp reaps stale validated | object + intent removed, failure_reason=validated_unclaimed_ttl |
| T65–T67| consistency triple violations | signedReadUrl/commit/delete with mismatched ws → 403 |

### 7.3 Test guardrails specific to Gate 2B

| # | Assertion |
|---|---|
| T2B-1 | `recordEventStrict` / `recordEventBestEffort` drop non-allow-listed keys (call with `{ signed_url: '...' }` → row has no such key) |
| T2B-2 | Helpers never insert `event_type` outside the 5 allowed values |
| T2B-3 | Server fns return generic error envelopes; raw Storage 4xx messages never appear in client response |
| T2B-4 | `storage.functions.ts` static analysis: greps for any import of `client.server` → must be zero |
| T2B-5 | `storage.functions.ts` contains ONLY `createServerFn` exports (no plain helpers — splitter prerequisite) |
| T2B-6 | Cron route returns 401 with no cleanup work when HMAC header invalid (verified via direct fetch) |
| T2B-7 | All `supabase.storage.from(...)` literals in handler bodies are `'temp-uploads'` (no dynamic bucket) |
| T2B-8 | **uploadInit strict audit:** with `app_events` insert stubbed to fail, response is `500`, no `signed_upload_url` field is present, and the `storage_upload_intents` row created in the same call has been deleted before return |
| T2B-9 | **signedReadUrl strict audit:** with `app_events` insert stubbed to fail, response is `500` and the response body contains no `url` field (credential never leaves the server) |
| T2B-10 | **commitUpload uses `.info()`:** static analysis of `storage.server.ts` finds `supabaseAdmin.storage.from('temp-uploads').info(` and finds **no** `.list(` call on `temp-uploads` in the validation path |
| T2B-11 | **commitUpload SDK availability check:** if `typeof supabaseAdmin.storage.from('temp-uploads').info !== 'function'`, the test fails loudly with `info_api_unavailable` (blocks silent downgrade to `.list()`) |
| T2B-12 | **cleanupTempUploads fails closed:** with `CRON_HMAC_SECRET` unset/empty, route returns `503`, no DB or Storage mutations occur, and no `storage.cleanup_temp` row is inserted |
| T2B-13 | **cleanupTempUploads invalid HMAC:** with secret set but bad signature header, route returns `401`, no cleanup work, no event |
| T2B-14 | **storage.functions.ts re-export hygiene:** static analysis confirms no `export * from '...server'`, no `export * from` anywhere in the file, and no `export { ... } from './storage.server'` (or any `*.server.ts`) |
| T2B-15 | **No service-role re-export path:** static analysis confirms `storage.functions.ts` does not directly or via re-export expose `supabaseAdmin` or any symbol from `@/integrations/supabase/client.server` |

---

## 8. Risks

1. **Storage `.info()` availability for size+MIME read.** `.info()` is the
   **required** API for `commitUpload`. If the installed `@supabase/storage-js`
   version does not expose `.info()`, implementation is **blocked** and must
   be reported back to Codex (see T2B-11). `.list()` is **not** an acceptable
   fallback — silently downgrading would change the metadata semantics
   (`.list()` returns directory listings, not authoritative object metadata).
   Mitigation: spike the `.info()` call in a throwaway script during
   implementation kickoff; if absent, raise the blocker before any code
   lands. Either way the bucket arg stays a literal.

2. **`attachSupabaseAuth` already wired?** The plan assumes `src/start.ts`
   already registers `attachSupabaseAuth` as `functionMiddleware` (Gate 1
   pattern). If not, the first protected serverFn call from the browser
   will 401. Mitigation: verify before implementing; one-line append if
   missing — surgical edit only.

3. **Cron HMAC secret not yet present.** `CRON_HMAC_SECRET` must be added
   before the route does any work. Until then the route fails closed with
   `503` (see §3.5). Adding the secret + scheduling pg_cron is deferred to
   a tiny follow-up (Gate 2C: secret + schedule + e2e test). The route is
   unit-tested in isolation in Gate 2B (T2B-12 / T2B-13).

4. **Service-role import graph.** TanStack's splitter is unforgiving —
   one misplaced re-export in `storage.functions.ts` makes the entire app
   refuse to build, or worse, leaks the service-role client into the client
   bundle. Mitigation: enforced by T2B-4 / T2B-5 / T2B-14 / T2B-15 static
   analysis tests, and by keeping every handler body in `storage.server.ts`
   (preferably behind a dynamic `await import('./storage.server')` inside
   each handler when the splitter supports it).

5. **Audit strictness split (resolved).** Per Codex Gate 2B v2:
   - Bearer-issuing operations (`uploadInit`, `signedReadUrl`) use
     `recordEventStrict`. Audit failure → no bearer leaves the server;
     compensating cleanup (intent delete) runs first; client sees `500`.
   - Non-bearer lifecycle events (`upload_validated`, `delete`,
     `cleanup_temp`) use `recordEventBestEffort`. Audit failure is logged
     but does not roll back the underlying operation. Storage + DB
     atomicity across a service boundary is not achievable, so this split
     is the strongest enforceable contract.

6. **`storage.upload_validated` size source of truth.** We trust Storage's
   reported `content_length`. A malicious uploader cannot exceed bucket cap
   (Supabase enforces `file_size_limit` at upload), so the worst case is a
   matching-or-undersized object. Acceptable.

7. **No SHA-256 in Gate 2.** Codex blocker. Re-confirmed: `commitUpload`
   never returns `sha256`. Hashing belongs to a later gate that processes
   the bytes (e.g., AV scan or PDF promotion pipeline).

---

## 9. Questions before implementation

Please confirm or correct each before I write any code:

1. **Test runner.** Use `bunx vitest run` for the server-fn tests
   (Node-side, with a per-test Supabase session)? Or do you want a Deno
   harness? Default = vitest.
2. **Persona seeding strategy.** OK to create the four personas + two
   workspaces in `beforeAll` via `supabaseAdmin`, then tear them down in
   `afterAll`? Or use a long-lived dev-only fixture seed?
3. **Cron route scope.** This plan defines the route handler and its
   tests but does NOT schedule it via `pg_cron`. Scheduling + adding
   `CRON_HMAC_SECRET` is deferred to a tiny follow-up gate. Confirm.
4. **`storage.functions.ts` aliasing.** OK to export both `commitUpload`
   and `validateUpload` from `storage.functions.ts`, both bound to the
   same handler, so existing call-sites can use either name? Or pick one
   canonical export?
5. **Error envelope shape.** Confirm `{ code: string, message: string }`
   with codes like `forbidden`, `invalid_input`, `rate_limited`,
   `invalid_state`, `expired`, `invalid_object`, `not_found`. Client maps
   codes → translated copy in later gates.
6. **`storage.signed_url.write` key reservation.** Keep it allow-listed in
   the DB function and wrapper even though Gate 2B doesn't use it, so a
   later promotion path can adopt it without another migration? Default =
   yes (already in the migration).
7. **Audit strictness (resolved in v2).** Per Codex Gate 2B v2: strict for
   bearer-issuing ops (`uploadInit`, `signedReadUrl`); best-effort for
   non-bearer lifecycle events. No further question — locked in.

---

## 10. Out of scope (re-confirmation)

No UI. No business CRM tables. No contacts/customers/properties/deals.
No billing/iyzico. No AI. No PDF generation. No admin panel. No support UI.
No final-bucket promotion. No SHA-256. No avatars. No AV scan.
No pg_cron schedule wiring. No new secrets requested in this gate.

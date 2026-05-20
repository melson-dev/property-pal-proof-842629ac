# Gate 2 — Storage & Security Baseline (Review-Only, v5)

Revised per third Codex review. Review-only: no migrations, no buckets, no code, no UI, no secrets. After your sign-off this goes back to Codex; only after Codex final approval do we produce `docs/gate2-migrations/`.

**Stack note (confirmed).** Server-mediated flows = TanStack `createServerFn` with `requireSupabaseAuth`. `SUPABASE_SERVICE_ROLE_KEY` stays in `src/lib/*.server.ts` / `*.functions.ts` server paths only; never imported into components, hooks, loaders, or any shared module.

**v5 deltas vs v4** (skim list — full detail inline):
1. **`uploadInit` accepts exactly ONE `target_kind` in Gate 2: `workspace_temp_upload`** with `target_payload = { workspace_id }`. Every other `target_kind` (including `property_photo`, `document_pdf`) is hard-rejected. Business validation for those targets requires CRM tables that do not exist yet.
2. **Generic `deleteObject` is removed from Gate 2.** Replaced with `storage.deleteTempUpload({ temp_object_key })`, which only deletes from `temp-uploads` and only against a matching intent. Final buckets get no generic service-role delete API in Gate 2.
3. **Intent status `committed` renamed to `validated`** (your preference). Allowed statuses: `initialized | validated | failed | expired`. Event renamed `storage.upload_committed` → `storage.upload_validated`. "validated" means the temp upload passed MIME/size/HEAD checks — NOT that bytes were promoted to a final bucket.
4. **Added DB CHECK constraints on `storage_upload_intents`:** `temp_bucket_id = 'temp-uploads'`, `expected_size_bytes > 0`, `char_length(temp_object_key) <= 1024`.
5. **`app_events.workspace_id` is durable UUID with NO FK** (recommendation; rationale in §7a). Same posture as `actor_user_id`. Append-only audit must not lose rows when a workspace is hard-deleted, and we explicitly do not want `ON DELETE SET NULL` reclassifying historical rows into the "global / platform-admin-only" bucket.
6. **New tests T48–T56** for the above.

---

## 1. Buckets (unchanged scope)

All Gate 2 buckets are **private** (`public = false`) except `public-assets`.

| Bucket | Purpose | Public? | MIME allow-list | Max object size | Lifecycle | Gate 2 client write path? |
|---|---|---|---|---|---|---|
| `property-photos` | CRM property images | private | `image/jpeg`, `image/png`, `image/webp`, `image/heic`, `image/heif` | 15 MB | none | **NONE** (no signed upload URL issued in Gate 2) |
| `generated-documents` | server-generated PDFs (future) | private | `application/pdf` | 25 MB | retain | **NONE, ever** — future writes only via server-side PDF flow |
| `temp-uploads` | staging area; **only** bucket clients can upload to | private | `image/jpeg`, `image/png`, `image/webp`, `image/heic`, `image/heif`, `application/pdf` (closed set) | 25 MB | TTL 24h via cron | yes — signed upload URL issued here only, only via `target_kind = 'workspace_temp_upload'` |
| `public-assets` | marketing/app static assets only | **public** | `image/jpeg`, `image/png`, `image/webp`, `image/svg+xml`, `font/woff2`, `text/css` | 5 MB | never holds tenant data | no client write in Gate 2 |

**Deferred (NOT created in Gate 2):** `support-attachments`, `avatars`.

### 1a. `generated-documents` clarification
Gate 2 creates **bucket + SELECT RLS policy baseline only**. No PDF pipeline, no `documents` metadata table, no UI, no client upload path, no signed upload URL.

### 1b. `property-photos` Gate 2 posture
Bucket and SELECT RLS policy baseline only. `uploadInit` cannot target `property-photos` in Gate 2 because the only accepted `target_kind` is `workspace_temp_upload`.

---

## 2. Path conventions

```
property-photos:       workspace/{workspace_id}/properties/{property_id}/photos/{photo_id}.{ext}   (no client write in Gate 2)
generated-documents:   workspace/{workspace_id}/documents/{document_id}/v{version}.pdf              (no client write, ever)
temp-uploads:          workspace/{workspace_id}/uploads/{actor_user_id}/{nanoid}.{ext}              (only writable bucket in Gate 2)
public-assets:         marketing/...                                                                 (no tenant data)
```

Rules:
- IDs in paths are lowercase canonical UUIDs or short opaque server-minted ids.
- **Object keys MUST NOT embed PII**: no original filenames, addresses, customer/contact names, phones, emails, note text, document titles. Server mints opaque keys via `nanoid` (or equivalent) plus structural ids only.
- `{workspace_id}` segment must match the workspace the caller proved membership in.
- File extensions whitelisted server-side; MIME re-verified server-side via HEAD after upload (`commitUpload` / `validateUpload`).

---

## 3. Access model

- All CRM buckets private. No public read on tenant buckets.
- **Read:** only via short-lived signed URL returned by an auth'd server fn.
- **Write:** in Gate 2, **only `temp-uploads`** accepts signed-upload writes from clients, and **only** via `target_kind = 'workspace_temp_upload'`. All other tenant-bucket writes are service-role-only. No client INSERT/UPDATE/DELETE policy on any tenant bucket.
- **Client never calls `supabase.storage.createSignedUrl` / `createSignedUploadUrl` directly.** Service-role key stays in `*.server.ts` / `*.functions.ts`.
- **Cross-workspace blocked at multiple layers:** server fn membership check + `storage.objects` SELECT RLS + signed URL grants only the exact object key.
- **Platform admin: metadata visibility only.** Platform admin may SELECT `storage.objects` rows for tenant buckets but **cannot obtain signed read URLs** for tenant private files in Gate 2.

### 3a. Signed URL TTLs

**Read signed URLs:** default 300 s, max 3600 s (server-enforced).

**Upload signed URLs (temp-uploads only):**
- Supabase `createSignedUploadUrl` issues a bearer credential with provider-side validity ~2 hours; we don't control that below the provider window.
- App-level write window is 900 s, enforced independently via `storage_upload_intents.app_expires_at`.
- **Consequence:** within the provider's ~2h bearer window a leaked signed upload URL can re-PUT bytes at the same `temp-uploads` key, but those bytes cannot be validated past `app_expires_at`. Because uploads land in `temp-uploads` only, any re-PUT only affects throwaway temp storage; final buckets are never directly reachable via signed upload URLs in Gate 2.
- **Future final-bucket writes** will either (a) wait for a sub-2h upload bearer mitigation or (b) use server-proxied uploads. Direct signed-URL writes to `property-photos` / `generated-documents` remain banned until that decision lands.

---

## 4. How Supabase Storage signed URLs interact with `storage.objects` RLS and our server authority (for Codex)

### 4a. What a Supabase signed URL actually is
A signed URL is a time-limited HMAC-bearing URL generated by the Storage service. Once issued, the URL grants direct object access **without re-checking RLS or caller JWT at use time**. Authority is decided at signing. Signing happens server-side, behind a membership check, behind rate-limiting, with issuance logged to `app_events` (URL never logged).

### 4b. Read path (download)
Server fn parses `workspace_id` from `object_key`, checks membership, consumes rate budget, calls `createSignedUrl`, records `storage.signed_url_issued` (URL excluded), returns `{ url, expires_at }`. `storage.objects` SELECT policy still load-bearing for `.list(...)` calls.

### 4c. Write path (upload) — v5 (single target_kind)

1. Client calls:
   ```
   storage.uploadInit({
     target_kind: 'workspace_temp_upload',
     target_payload: { workspace_id },
     mime,
     size_bytes
   })
   ```
   There is no `bucket` parameter — bucket is always `temp-uploads` and is set server-side.
2. Server fn (`requireSupabaseAuth`):
   - **Hard-rejects** any `target_kind` other than `'workspace_temp_upload'` (rejected list explicitly includes `property_photo`, `document_pdf`, `property-photos`, `generated-documents`, and any unknown string).
   - Extracts `workspace_id` from `target_payload`. Rejects if missing, malformed, or not a UUID.
   - Validates caller has role ≥ `agent` in that workspace.
   - Validates `mime` against `temp-uploads` allow-list; validates `size_bytes` against `temp-uploads` cap.
   - Consumes `storage.upload_init` rate budget for that workspace.
   - Mints opaque `temp_object_key = workspace/{ws}/uploads/{actor}/{nanoid}.{ext}` — **no PII** from `target_payload` is ever embedded (and Gate 2's `target_payload` shape carries none).
   - Inserts `storage_upload_intents` row with `status='initialized'`, `target_kind='workspace_temp_upload'`, `app_expires_at = now() + 900s`, `temp_bucket_id='temp-uploads'`.
   - Calls `supabaseAdmin.storage.from('temp-uploads').createSignedUploadUrl(temp_object_key)`. The bucket argument is a compile-time string literal in the implementation; it is never read from input.
   - Records `storage.upload_init` in `app_events` (no URL).
   - Returns `{ temp_bucket_id: 'temp-uploads', temp_object_key, signed_upload_url, expires_at_app, expires_at_provider, max_bytes }`.
3. Client PUTs bytes to `signed_upload_url`.
4. Client calls `storage.commitUpload({ temp_object_key })` (also exported as alias `storage.validateUpload` to match v5 status naming; both names invoke the same server fn).
5. Server fn:
   - Looks up matching intent by `temp_object_key`.
   - Rejects if not found, status ≠ `initialized`, or `app_expires_at < now()` (transitions to `expired` and queues object for deletion).
   - Verifies the caller is the same `actor_user_id` recorded on the intent, AND still has role ≥ agent in the intent's workspace.
   - HEADs the object in `temp-uploads`; verifies `content-type == expected_mime` and `content-length <= expected_size_bytes`.
   - On success: status → `validated`, `validated_at = now()`, records `storage.upload_validated` exactly once. **Does not promote to any final bucket in Gate 2.**
   - On failure: deletes the temp object, status → `failed` with `failure_reason`.
   - Returns `{ ok, size, mime }` — **no `sha256`**.

### 4d. Delete path — v5 (temp-only)

Generic `storage.deleteObject({ bucket, object_key })` is **removed from Gate 2**.

Replacement:
```
storage.deleteTempUpload({ temp_object_key }) -> { ok }
```
Server fn behavior:
- Requires authenticated session.
- Looks up `storage_upload_intents` row by `temp_object_key`. Rejects if not found.
- Validates caller has role ≥ `agent` in the intent's workspace.
- Hard-rejects if `temp_object_key` does not start with the temp-uploads path prefix, or if the (defensively re-checked) bucket-of-record is anything other than `temp-uploads`. Keys that look like `property-photos`, `generated-documents`, or `public-assets` paths are rejected.
- Hard-rejects malformed keys (path parser §9 fails).
- Calls `supabaseAdmin.storage.from('temp-uploads').remove([temp_object_key])`. Bucket arg is a compile-time literal.
- If intent was `initialized`, transitions it to `expired` with `failure_reason='deleted_by_user'`. If already `validated`/`failed`/`expired`, status is unchanged.
- Records `storage.delete` event.

Final-bucket deletes (`property-photos`, `generated-documents`) have **no Gate 2 API**. Deferred to each future gate which will encode trash/restore semantics.

### 4e. `storage.objects` write/delete policy posture (unchanged from v3/v4)
Tenant buckets: **SELECT-only** for `authenticated`. No client INSERT/UPDATE/DELETE policy. All writes via `supabaseAdmin` server fns.

### 4f. SELECT policy IS load-bearing
SELECT on `storage.objects` IS consulted whenever any user-authenticated client reads the table. Must be correct on day one.

---

## 5. RLS / storage policy strategy (unchanged from v4)

Private helpers (`SECURITY DEFINER`, `SET search_path = ''`, no client EXECUTE grant — explicitly tested in T31):

```
private._internal_storage_workspace_id(name text) returns uuid
private._internal_can_access_workspace_object(name text) returns boolean
```

Per tenant bucket (`property-photos`, `generated-documents`, `temp-uploads`):

| Op | role | predicate |
|---|---|---|
| SELECT | authenticated | `bucket_id = '<bucket>' AND private._internal_can_access_workspace_object(name)` |
| SELECT (platform admin) | authenticated | `bucket_id IN (tenant buckets) AND current_user_is_platform_admin()` — metadata only |
| INSERT / UPDATE / DELETE | — | **no policy** → denied for all client roles |

`public-assets`:
- SELECT: `anon, authenticated` — `bucket_id = 'public-assets'`.
- INSERT / UPDATE / DELETE: no policy in Gate 2.

---

## 6. `storage_upload_intents` — v5 schema

```
public.storage_upload_intents (
  id                  uuid primary key default gen_random_uuid(),
  workspace_id        uuid not null,                    -- durable; no FK (matches app_events posture)
  temp_bucket_id      text not null
                       check (temp_bucket_id = 'temp-uploads'),
  temp_object_key     text not null unique
                       check (char_length(temp_object_key) <= 1024),
  target_kind         text not null
                       check (target_kind = 'workspace_temp_upload'),   -- Gate 2: single value
  target_payload      jsonb not null default '{}'::jsonb,               -- { workspace_id }; NO PII
  actor_user_id       uuid null,                                        -- no FK to auth.users
  expected_mime       text not null,
  expected_size_bytes bigint not null
                       check (expected_size_bytes > 0),
  status              text not null
                       check (status in ('initialized','validated','failed','expired')),
  app_expires_at      timestamptz not null,
  created_at          timestamptz not null default now(),
  validated_at        timestamptz null,
  failure_reason      text null
)
```

Indexes: `(workspace_id, status, created_at desc)`, `(status, app_expires_at)`.

**RLS:** enabled. **No client INSERT/UPDATE/DELETE policy. No client SELECT policy in Gate 2.** Server-only access via service-role.

**Gate 2 contract:**
- `temp_bucket_id` always `temp-uploads` (DB-enforced).
- `target_kind` always `workspace_temp_upload` (DB-enforced).
- `commitUpload` (aka `validateUpload`) requires a matching `initialized` intent; refuses expired; verifies MIME/size; transitions to `validated` exactly once.
- Does **not** promote bytes anywhere.
- `cleanupTemp` deletes expired/uncommitted temp objects and marks intents `expired`.

---

## 7. `app_events` — v5

```
public.app_events (
  id            bigserial primary key,
  occurred_at   timestamptz not null default now(),
  workspace_id  uuid null,                   -- durable UUID; NO FK (see §7a)
  actor_user_id uuid null,                   -- durable UUID; NO FK
  event_type    text not null
                 check (event_type in (
                   'storage.upload_init',
                   'storage.signed_url_issued',
                   'storage.upload_validated',
                   'storage.delete',
                   'storage.cleanup_temp'
                 )),
  subject_type  text null,
  subject_id    text null,
  ip_hash       text null,
  user_agent    text null,
  metadata      jsonb not null default '{}'::jsonb
)
```

**RLS on. SELECT policy (unchanged from v4):**
```
( workspace_id IS NOT NULL
  AND public.current_user_is_workspace_member(workspace_id) )
OR public.current_user_is_platform_admin()
```

Other rules:
- Append-only trigger blocks UPDATE and DELETE for everyone (service-role bypasses RLS but trigger still fires).
- Indexes: `(workspace_id, occurred_at desc)`, `(event_type, occurred_at desc)`.
- Code-level metadata allow-list per event_type lives in `src/lib/events.server.ts`.

### 7a. FK posture for `app_events.workspace_id` (recommendation: NO FK)

Recommendation: **no FK** on `workspace_id` (nor on `actor_user_id`). Rationale:

- `app_events` is append-only, immutable audit. Audit rows must outlive the subjects they describe.
- A FK with `ON DELETE CASCADE` would silently destroy audit history if a workspace is hard-deleted — unacceptable.
- A FK with `ON DELETE SET NULL` would reclassify historical workspace-scoped rows into the "global / platform-admin-only" bucket (`workspace_id IS NULL`), changing who can see them after the fact. Also unacceptable.
- A FK with `ON DELETE RESTRICT` would block workspace deletion entirely (or force a special "purge audit" path), tightly coupling audit retention to product lifecycle.
- A FK with `ON DELETE NO ACTION` is effectively RESTRICT at commit time, same problem.

Since Gate 2 has no workspace hard-delete flow yet, the decision is forward-looking: leave `workspace_id` as a durable UUID with no FK so audit rows are stable regardless of later deletion semantics. If we later want referential reporting, we can JOIN at query time and tolerate orphan UUIDs; we cannot un-cascade lost audit rows.

Same reasoning for `actor_user_id` (already no FK in v4).

PII-safe logging (enforced by `recordEvent`): never raw notes / AI / document contents / file bytes / full addresses / payment data / secrets / raw email body / raw IP / signed URL itself. Allowed: ids, sizes, durations, `bucket_id`, `object_key`, `ttl_seconds`, error codes, hashes.

Auth sign-in/sign-out events deferred.

---

## 8. Rate limiting — v5 (unchanged from v4)

Workspace-scoped only.

```
public.rate_limit_counters (
  workspace_id uuid not null,
  key          text not null,
  window_start timestamptz not null,
  count        int  not null,
  primary key (workspace_id, key, window_start)
)
```

RLS on; no client policies.

- `private._internal_rate_check(_ws, _key, _limit, _window_seconds) returns boolean` — UPSERT … RETURNING; not exposed.
- `public.server_consume_rate_limit(_ws, _key, _limit, _window_seconds) returns boolean` — `SECURITY DEFINER`, `SET search_path = ''`, REVOKE from public/anon/authenticated, GRANT EXECUTE to `service_role`.

Wrapper validation:
- `_key` must be in fixed allow-list (`storage.signed_url.read`, `storage.signed_url.write`, `storage.upload_init`); unknown keys raise.
- `_limit > 0`.
- `0 < _window_seconds <= 86400`.
- `_ws NOT NULL`.

Approved Gate 2 limits (per workspace per hour): `storage.signed_url.read` 600, `storage.signed_url.write` 200, `storage.upload_init` 200.

Nightly cron purges counter rows older than 7 days.

---

## 9. Path parser hardening (unchanged from v3)

`private._internal_storage_workspace_id(name text) returns uuid` returns null unless: not null, length ≤ 1024, starts with `workspace/`, no `//`, no `\`, no `..`, no empty segments, second segment matches lowercase canonical UUID regex, at least one segment after `workspace/{uuid}/`. UUID cast inside PL/pgSQL with `EXCEPTION WHEN invalid_text_representation THEN return null`.

---

## 10. Server-function contracts — v5

All under `src/lib/storage.functions.ts`, `requireSupabaseAuth`, zod-validated, `recordEvent` instrumented. Service-role-using files are `*.server.ts` / `*.functions.ts` only.

```
storage.uploadInit({
  target_kind: 'workspace_temp_upload',     // ONLY accepted value in Gate 2
  target_payload: { workspace_id: uuid },   // structural only; NO PII
  mime: string,
  size_bytes: number
}) -> {
  temp_bucket_id: 'temp-uploads',
  temp_object_key: string,
  signed_upload_url: string,
  expires_at_app: ISO,
  expires_at_provider: ISO,
  max_bytes: number
}
// Rejects any other target_kind (incl. 'property_photo', 'document_pdf',
// 'property-photos', 'generated-documents', or unknown strings).

storage.signedReadUrl({ bucket, object_key, ttl_seconds? })
  -> { url, expires_at }
  // ttl_seconds capped at 3600

storage.commitUpload({ temp_object_key })
  -> { ok, size, mime }
  // alias: storage.validateUpload (same handler).
  // No sha256. No promotion. Idempotent: second call after status='validated' returns
  // 409-style rejection and does NOT emit a second storage.upload_validated event.

storage.deleteTempUpload({ temp_object_key })
  -> { ok }
  // Temp-only. Rejects final-bucket / public-assets / malformed keys.

(cron-only) cleanupTemp()
  -> { deleted_objects, expired_intents }
```

`cleanupTemp` at `src/routes/api/public/cron/cleanup-temp-uploads.ts`, HMAC-verified via `CRON_HMAC_SECRET`. Not user-callable.

Secret added only at apply time: `CRON_HMAC_SECRET`.

---

## 11. Tests (all must pass before Gate 2 closes)

Real authenticated sessions. Personas: workspace-A agent (user A), workspace-A second agent (user A2), workspace-B viewer (user B), platform admin (non-member).

| # | Test | Expected |
|---|---|---|
| T1 | anon SELECT on `storage.objects` for any tenant bucket | denied |
| T2 | non-member SELECT on other-workspace object row | denied (RLS) |
| T3 | member SELECT on own-workspace object row | allowed |
| T4 | `signedReadUrl` for object in non-member workspace | 403; no URL; no event |
| T5 | `signedReadUrl` for own-workspace object | 200; event recorded; URL absent from metadata |
| T6 | `uploadInit` with `target_payload.workspace_id` of a workspace caller is not a member of | 403 |
| T7 | After upload to A, B-member calls `signedReadUrl` for that key | 403 |
| T8 | Platform admin calls `signedReadUrl` for tenant file | 403 |
| T9 | Platform admin SELECT `storage.objects` metadata for tenant bucket | rows visible |
| T10 | `cleanupTemp` removes objects older than 24h; intents → `expired` | older gone, newer remain |
| T11 | 201st `uploadInit` in window | 429; no signed URL; counter incremented |
| T12 | UPDATE/DELETE on `app_events` from any role | denied (trigger) |
| T13 | `recordEvent` with metadata key outside per-event allow-list | rejected server-side |
| T14 | anon SELECT on `public-assets` object | allowed |
| T15 | `public-assets` write attempt from anon | denied |
| T16 | `public-assets` write attempt from authenticated user-client | denied |
| T17 | Direct user-client upload to any tenant bucket | denied (no INSERT policy) |
| T18 | Direct user-client `.update()` / `.remove()` against tenant bucket | denied |
| T19 | `uploadInit` (target_kind=`workspace_temp_upload`) → signed upload PUT to `temp-uploads` | 200 |
| T20 | `commitUpload` with no matching intent | denied; object deleted |
| T21 | `commitUpload` after `app_expires_at` elapsed | denied; intent → `expired`; object queued for cleanup |
| T22 | Reuse signed upload URL to PUT a *different* temp key | second `commitUpload` denied (no intent for that key); orphan reaped |
| T23 | Reuse signed upload URL to overwrite same key after validation | second commit rejected (intent ≠ initialized); no second validated event |
| T24 | `uploadInit` with `target_kind='property_photo'` | rejected in Gate 2 |
| T25 | `uploadInit` with `target_kind='document_pdf'` | rejected in Gate 2 |
| T26 | `uploadInit` only ever calls `createSignedUploadUrl` on `temp-uploads` | integration test asserts bucket parameter is the literal `'temp-uploads'` |
| T27 | `commitUpload` response shape | contains `{ ok, size, mime }`; does NOT contain `sha256` |
| T28 | `commitUpload` MIME mismatch | object deleted; intent → `failed`; no `upload_validated` event |
| T29 | `commitUpload` size > `expected_size_bytes` | object deleted; intent → `failed` |
| T30 | Path parser fuzz: uppercase UUID, non-UUID, missing segment, extra slash, double slash, backslash, `..`, length > 1024 | each returns null → policy denies |
| T31 | `private._internal_*` helpers called inside `storage.objects` policy with no client EXECUTE grant | policy evaluation still succeeds |
| T32 | Platform admin can `list` tenant metadata but `signedReadUrl` denied | both confirmed |
| T33 | `app_events` client INSERT / UPDATE / DELETE | denied |
| T34 | `storage_upload_intents` client INSERT / UPDATE / DELETE / SELECT | denied (no policies in Gate 2) |
| T35 | Normal authenticated user SELECTs `app_events` where `workspace_id IS NULL` | denied (zero rows) |
| T36 | Workspace member SELECTs `app_events` where `workspace_id` = own ws | allowed |
| T37 | Workspace member SELECTs `app_events` where `workspace_id` = other ws | denied |
| T38 | Platform admin SELECTs `app_events` where `workspace_id IS NULL` | allowed |
| T39 | Platform admin SELECTs `app_events` across all workspaces | allowed |
| T40 | Concurrent `server_consume_rate_limit` (N parallel) | total count = N; no lost updates |
| T41 | `server_consume_rate_limit` with unknown key | raises; no row written |
| T42 | `server_consume_rate_limit` with `_limit <= 0` | raises |
| T43 | `server_consume_rate_limit` with `_window_seconds <= 0` or `> 86400` | raises |
| T44 | `server_consume_rate_limit` callable by `service_role`, NOT by `anon`/`authenticated` | confirmed via direct RPC tests |
| T45 | Cron endpoint with invalid HMAC | 401; no cleanup |
| T46 | Object keys minted by `uploadInit` never embed PII | `temp_object_key` matches `workspace/{uuid}/uploads/{uuid}/{nanoid}.{ext}` regex only |
| T47 | Import-graph: no non-`*.server.ts`/`*.functions.ts` file imports `@/integrations/supabase/client.server` | zero matches |
| T48 | `uploadInit` accepts only `target_kind='workspace_temp_upload'` | every other value rejected (incl. random fuzzed strings) |
| T49 | `uploadInit` rejects unknown `target_kind` | 400/403; no intent row written; no event recorded |
| T50 | `deleteTempUpload` rejects keys under `property-photos/...` | rejected; no object touched |
| T51 | `deleteTempUpload` rejects keys under `generated-documents/...` and `public-assets/...` | rejected |
| T52 | User B cannot `commitUpload`/`validateUpload` user A's temp upload (different workspace) | rejected; A's intent untouched |
| T53 | User B cannot `deleteTempUpload` user A's temp upload (different workspace) | rejected; object intact |
| T54 | Double `commitUpload`/`validateUpload` on same intent | second call rejected; exactly one `storage.upload_validated` event in `app_events` |
| T55 | `signedReadUrl` with malformed `object_key` (fails path parser) | 403; no URL; no `storage.signed_url_issued` event |
| T56 | `signedReadUrl` with `ttl_seconds > 3600` | rejected at zod layer; no URL; no event |
| T57 | Bucket config matches plan: only `public-assets` has `public=true`; MIME and size caps match §1 | verified via `storage.buckets` SELECT and Storage config |
| T58 | A2 (same workspace as A, role ≥ agent) attempts to `commitUpload` A's intent | rejected (actor mismatch even within workspace) |

---

## 12. Migration / file plan (only produced after sign-off)

```
0010_gate2_storage_buckets.sql           buckets + bucket config
0011_gate2_storage_helpers.sql           private._internal_storage_* (hardened parser)
0012_gate2_storage_policies.sql          per-bucket RLS: SELECT-only tenant + admin metadata SELECT
0013_gate2_app_events.sql                app_events + event_type CHECK + tightened SELECT RLS + append-only trigger (no FK on workspace_id / actor_user_id)
0014_gate2_storage_upload_intents.sql    storage_upload_intents v5 (single target_kind, CHECKs) + RLS
0015_gate2_rate_limit.sql                rate_limit_counters + _internal_rate_check + server_consume_rate_limit (input-validated) + GRANT
0016_gate2_grants.sql                    grants/revokes consolidation
```

Code (server only):
```
src/lib/storage.functions.ts     uploadInit (single target_kind), signedReadUrl,
                                 commitUpload (alias validateUpload, no sha256, idempotent),
                                 deleteTempUpload (temp-only)
src/lib/storage.server.ts        path mint, MIME check, HEAD verify, allow-lists, intent helpers
src/lib/events.functions.ts      recordEvent (server-only)
src/lib/events.server.ts         per-event metadata allow-lists
src/lib/rate-limit.server.ts     wrapper around server_consume_rate_limit RPC
src/routes/api/public/cron/cleanup-temp-uploads.ts   HMAC-verified
```

---

## 13. RLS / storage policy test plan (process)

- Real authenticated sessions via JS client; no shortcuts through the migration role.
- Supabase linter run after each migration; new warnings fixed or explicitly accepted with reason.
- Failing test blocks Gate 2 close. No partial close.

---

## 14. Risks

1. **Provider upload bearer (~2h) > app write window (900s).** Mitigated: temp-uploads-only writes, intent expiry blocks validation, cleanup reaps orphans.
2. **No client write policy on tenant buckets.** Intended; failure mode is loud.
3. **`temp-uploads` cleanup depends on external cron.** HMAC'd route + documented cron config.
4. **Platform-admin metadata visibility could leak via filenames.** Opaque server-minted keys; Gate 2 `target_payload` carries only `{ workspace_id }`.
5. **`rate_limit_counters` growth.** Nightly purge.
6. **No AV scan.** Accepted; documented.
7. **Signed URL leakage.** Read TTL short; URL never logged; upload bearer scoped to `temp-uploads`.
8. **HEIC/HEIF inline rendering.** Browser-dependent; transcode is a later gate.
9. **`server_consume_rate_limit` GRANT pattern.** Validated at apply time.
10. **No SHA-256 verification at commit time.** Accepted: HEAD-only verification (MIME + size).
11. **`app_events.workspace_id` has no FK.** Accepted: durable UUID is required for append-only audit (see §7a). Reports will tolerate orphan UUIDs after future workspace deletion.
12. **Single Gate 2 `target_kind` means temp-uploads will accumulate "unowned" validated objects.** Accepted: validated bytes that no future gate has claimed still age out via the 24h `cleanupTemp` TTL.

---

## 15. Explicitly out of scope for Gate 2

- contacts / customers / properties / deals / tickets business tables
- photo upload UI, property gallery, document viewer
- PDF generation, documents metadata table, documents UI
- AI features, AI gateway wiring
- billing / iyzico / plan limits (rate limit ≠ plan limit)
- admin panel UI
- support ticket UI, `support-attachments` bucket
- avatars bucket and avatar UI
- per-user rate limits
- AV scanning
- image transcode / thumbnails / EXIF stripping
- auth sign-in/sign-out events
- server-proxied uploads
- client INSERT/UPDATE/DELETE policies on tenant buckets
- direct signed-upload URLs to `property-photos` or `generated-documents`
- temp→final bucket promotion (deferred to each owning gate)
- SHA-256 content hash verification at commit
- `storage_upload_intents` client SELECT policy
- generic `deleteObject({ bucket, object_key })` API
- any `target_kind` other than `workspace_temp_upload`
- FK from `app_events` to `workspaces` or `auth.users`
- FK from `storage_upload_intents` to `workspaces` or `auth.users`

---

## 16. What Codex should re-review before SQL is applied

1. Path-derivation helper across T30 fuzz set.
2. Tenant-bucket SELECT-only policy posture + absence of client write policies.
3. `storage_upload_intents` v5 schema (single `target_kind`, CHECK constraints, status machine `initialized|validated|failed|expired`, server-only access).
4. Signed-URL authority model: `uploadInit` cannot sign anything other than `temp-uploads`; bucket arg is a literal.
5. Upload TTL language: provider ~2h, app 900s via intent, temp-bucket-only.
6. `commitUpload`/`validateUpload` validation: intent match, actor match, workspace membership match, MIME, size, expiry, idempotency (T54), response shape excludes `sha256`.
7. `deleteTempUpload` posture: temp-only, intent-bound, rejects final-bucket and public-assets keys, rejects malformed keys.
8. `app_events` append-only trigger + tightened SELECT policy.
9. `app_events` no-FK posture (§7a) — confirm rationale is acceptable.
10. `rate_limit_counters` UPSERT atomicity; wrapper input validation; GRANT to `service_role` only.
11. Object-key PII guarantee given Gate 2's `target_payload = { workspace_id }`.
12. Linter delta: every new `SECURITY DEFINER` has `SET search_path = ''`.
13. Service-role import-graph hygiene (T47).
14. Helper `private._internal_*` policy evaluation with no client EXECUTE (T31).

---

**Status:** review-only, v5. Stopping here. No buckets, no migrations, no code files, no secrets requested, no UI. Awaiting your OK to forward to Codex.

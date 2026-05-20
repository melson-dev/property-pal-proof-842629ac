# Gate 3 — Server Functions & RPC Contracts (REVIEW-ONLY)

Status: **review-only**. No TypeScript implemented. No SQL applied. Pairs with `docs/gate3-migrations/0028_gate3_rpcs.sql`.

This directory specifies:
- `rpc-contracts.md` — the 10 service-role-only Postgres RPC contracts (one section per mutation).
- `server-functions.md` — the 10 thin TanStack `createServerFn` wrappers.

## Cross-cutting rules

### RPC layer (Postgres, `SECURITY DEFINER`, service-role-only)

Every Gate 3 mutation RPC:
1. Takes **`_actor_user_id uuid` as the first parameter** (mandatory).
2. Does **NOT** call `auth.uid()` for end-user authorization. Inside `SECURITY DEFINER`, `auth.uid()` resolves to the service-role identity and is useless for authz.
3. Does **NOT** call `public.current_user_*` wrappers (same reason — they bind to `auth.uid()`).
4. Authorizes via `private._internal_*` helpers, passed `_actor_user_id` explicitly:
   - `private._internal_is_workspace_member(_workspace_id, _actor_user_id)`
   - `private._internal_has_min_workspace_role(_workspace_id, _actor_user_id, _min)`
5. `SECURITY DEFINER`, `SET search_path = ''`, fully schema-qualified references.
6. `SELECT ... FOR UPDATE` the target row; derives `workspace_id` from the loaded row; authorizes against the **derived** workspace.
7. Caller-supplied `workspace_id` in payload is **never used as authorization source**. It is either rejected outright or required to equal the loaded value.
8. Validation + mutation happen in the **same transaction** (the RPC body).
9. Returns a small non-PII DTO: `(row_id uuid, workspace_id uuid, event_type text, metadata jsonb)`. Metadata is allow-listed (no names/emails/phones/notes/addresses).
10. Maps typed DB errors (and SQLSTATE `23505` on the partial UNIQUE) to stable `gate3.*` codes. Does not leak Postgres constraint names.
11. `REVOKE ALL FROM public, anon, authenticated; GRANT EXECUTE TO service_role`. Browser/client cannot invoke directly (PostgREST returns `42501`).

### TanStack server function layer (TypeScript, thin wrapper)

Every Gate 3 mutation server function:
1. Requires authenticated user via `requireSupabaseAuth`.
2. Validates input with **Zod**. No PII echoed in error messages.
3. Passes `_actor_user_id = caller_user_id` to the RPC.
4. Calls **exactly one** `supabaseAdmin.rpc('server_gate3_*', {...})` — no `.select()` / `.update()` / `.insert()` / `.delete()` chains on `contacts` or `customers`.
5. Maps typed `gate3.*` errors from the RPC to stable API responses / HTTP statuses.
6. After RPC success, calls `recordEventBestEffort({...})` using the DTO returned by the RPC.

### No-split-transaction checklist (must appear in every server-fn doc)

- [ ] Handler body contains **exactly one** `supabaseAdmin.rpc('server_gate3_*', ...)` call.
- [ ] Handler body contains **zero** `supabaseAdmin.from('contacts'|'customers').<verb>(...)` calls for any mutating verb (`update`, `insert`, `delete`, `upsert`).
- [ ] `_actor_user_id` passed equals `context.userId` (from `requireSupabaseAuth`).
- [ ] No client-supplied `workspace_id` is trusted; if forwarded, it's only as advisory data and the RPC will reject on mismatch.
- [ ] Best-effort `recordEventBestEffort` happens **after** RPC success, never atomically conflated with it.
- [ ] Static AST scan T99 covers this file.

## File map

| File | What it covers |
|------|----------------|
| `rpc-contracts.md` | All 10 Postgres RPC contracts (signature, locks, authz, payload, errors, DTO) |
| `server-functions.md` | All 10 TanStack server functions (input Zod schemas, RPC call, error mapping, event recording) |

## Why a separate RPC per mutation (not a generic JSON-patch RPC)

Codex requirement: **typed and narrow signatures, not generic JSON patch blobs.** A generic `gate3_mutate(entity text, action text, payload jsonb)` RPC would:
- Make grant scoping impossible (single `EXECUTE` controls 10 unrelated operations).
- Hide which actions perform which locks → reviewer cannot statically reason about race safety.
- Break the AST scan T99 (single call site can't be mapped to a specific mutation).
- Make typed error mapping ambiguous.

Per-mutation RPCs keep authorization, locks, and error mapping **inspectable per function**.

## Why `_actor_user_id` is explicit

Inside a `SECURITY DEFINER` function called via `supabaseAdmin`, `auth.uid()` reflects the **service role**, not the end user. End-user identity is only available through the value the calling TanStack server function chose to pass in. Making `_actor_user_id` the first parameter:
- Forces every call site to think about whose identity is being claimed.
- Lets the RPC enforce authorization against the loaded row's workspace using `private._internal_*(workspace_id, _actor_user_id, ...)`.
- Makes the static check (T99) trivial — every `server_gate3_*` signature must start with `_actor_user_id uuid`.

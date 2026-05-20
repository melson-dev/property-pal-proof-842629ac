# Gate 3 — Security Note (REVIEW-ONLY)

Status: **review-only**. Companion to `docs/gate3-contacts-customers/README.md` (v6), `docs/gate3-migrations/`, and `docs/gate3-server-functions/`.

This note explains the **why** behind each Gate 3 security decision so future contributors do not unwind them while iterating on UI or features.

---

## 1. Why all mutations are service-role-only Postgres RPCs

**Decision.** Every Gate 3 mutation (`contact.{create,update,trash,restore}`, `customer.{create,update,changeStatus,assign,trash,restore}`) is implemented as a single `private._internal_gate3_*` core + `public.server_gate3_*` thin wrapper, invoked via `supabaseAdmin.rpc(...)`.

**Why.**
- `SELECT ... FOR UPDATE` only protects against races inside the **same Postgres transaction**. Supabase PostgREST executes each `supabaseAdmin.from(...).select()` / `.update()` as a separate request → separate transaction → row lock released between them. Loaded-row authorization, trash-block-on-active-customer, restore-uniqueness, and customer-create / contact-trash serialization all need true atomicity.
- A single RPC body is the only place where lock acquisition, authorization decision, validation, and mutation all run in one tx.
- Per-mutation RPCs (not a generic `gate3_mutate(...)` blob) keep each operation's grants, locks, and error mapping reviewable in isolation.

**What this prevents.** Cross-workspace spoofing under service-role; orphan customers pointing at trashed contacts; duplicate active `(workspace_id, contact_id)` from concurrent restore; partial trash state (`deleted_at` set but `deleted_by`/`purge_after` missing).

---

## 2. Why `_actor_user_id` is explicit on every RPC

**Decision.** Every Gate 3 RPC signature starts with `_actor_user_id uuid`, supplied by the TanStack server function from `context.userId` (authenticated session).

**Why.**
- Inside a `SECURITY DEFINER` function called via `supabaseAdmin`, `auth.uid()` reflects the **service-role identity**, not the end user. Reading `auth.uid()` inside a service-role RPC for authorization would either silently authorize the service role (security hole) or always return NULL (broken).
- Making the actor explicit forces every call site to think about whose identity it is asserting and makes static analysis trivial: the apply-time check `0028_gate3_rpcs.sql` aborts the migration if any `server_gate3_*` function omits `_actor_user_id uuid` as its first parameter.
- It also defends against a class of bugs where a future server fn forgets to pass the user — the RPC raises `gate3.actor_field_required` instead of silently mutating as nobody.

**What this prevents.** Privilege confusion between service role and end user; silent mutations attributed to no actor; inconsistent audit trail.

---

## 3. Why `auth.uid()` is forbidden inside service-role RPCs

**Decision.** No `public.server_gate3_*` or `private._internal_gate3_*` body may reference `auth.uid()` for end-user authorization. The apply-time check `gate3.rpc_authz_invariant` aborts the migration if any does.

**Why.** Same reason as #2: `auth.uid()` under `SECURITY DEFINER` + service-role is not the end user.

**Where it is OK.** Triggers that fire on `authenticated` user writes (none in Gate 3 — all writes are service-role) could in principle still check `auth.uid()`. Gate 3's trash-state guard instead uses `private._internal_is_service_context()` (§5) because the goal is to detect the **service-role write path**, not the user.

---

## 4. Why `public.current_user_*` wrappers are forbidden inside service-role RPCs

**Decision.** No Gate 3 RPC may call `public.current_user_is_workspace_member(...)`, `public.current_user_has_min_workspace_role(...)`, or `public.current_user_is_platform_admin(...)`.

**Why.** Those wrappers internally call `auth.uid()` to fetch the caller's user id. Under service-role they return checks for the service role, which is meaningless for end-user authorization.

**What to use instead.** The `private._internal_*` family already accepts `_user_id` as a parameter (defined in Gate 1):
- `private._internal_is_workspace_member(_workspace_id, _user_id)`
- `private._internal_has_min_workspace_role(_workspace_id, _user_id, _min)`
- `private._internal_is_platform_admin(_user_id)`

Gate 3 RPCs pass `_actor_user_id` into these directly. This pattern is identical to how Gate 2 storage helpers handle the same problem.

---

## 5. Why `private._internal_is_service_context()` replaces `auth.uid() is null`

**Decision.** The trash-state guard trigger uses `private._internal_is_service_context()` to allow `deleted_at` / `deleted_by` / `purge_after` mutations only from service-role.

**Why.** `auth.uid() is null` is true for **both** the service role **and** anonymous / no-JWT contexts. If a future grant or policy mistake ever lets an `anon` UPDATE reach the trigger, `auth.uid() is null` would silently permit trash-state tampering. `_internal_is_service_context()` checks `auth.role() = 'service_role'` AND `current_setting('request.jwt.claim.role', true) = 'service_role'` (ORed for cross-version safety), so anon/no-JWT contexts are rejected even if a misconfigured policy lets them in.

---

## 6. Why platform admin has no CRM RLS escape hatch

**Decision.** No CRM policy contains `OR public.current_user_is_platform_admin(...)`. No Gate 3 RPC accepts platform-admin status as a substitute for workspace membership. A platform admin who is not a member of the target workspace at the required role is rejected at both layers.

**Why.**
- CRM tables hold customer PII (names, emails, phones). Cross-workspace read by support staff requires an **audited** path with explicit reason capture, not a passive RLS escape.
- Gate 2's `platform_admin_audit` table already exists for the future audited admin-access server function. Gate 3 simply does not open the RLS hatch.
- A future "platform-admin assisted access" feature can add a dedicated `private._internal_gate3_admin_*` RPC that writes to `platform_admin_audit` and emits a distinct `app_events` type. That feature is **explicitly out of scope** for Gate 3.

**What this prevents.** Silent cross-tenant CRM access by accidentally-overprivileged staff.

---

## 7. Why `contacts.notes` is deferred

**Decision.** No `notes` column on `public.contacts`. T48 asserts its absence.

**Why.**
- Free-form notes carry the highest PII / sensitivity per byte (medical info, complaints, internal commentary).
- Audit redaction rules and PII classification are non-trivial. Adding them under Gate 3's velocity would couple two unrelated risk surfaces.
- Notes belong in a dedicated `notes` / activities gate with its own RLS, redaction triggers, and `app_events` metadata rules.

---

## 8. Why `app_events` are recorded best-effort after the RPC

**Decision.** TanStack server functions call `recordEventBestEffort(...)` **after** the RPC returns. If event recording fails, the mutation still succeeds and the failure is logged but not re-raised.

**Why.**
- Gate 3 does not issue bearer credentials in `app_events`. Direct client DML on `contacts`/`customers` is denied, so the worst-case attacker who suppresses event recording cannot also mutate the row — they can only blind the audit trail for a successful mutation they were already allowed to make.
- Making the event insert atomic with the mutation would require either (a) inserting from inside the RPC (couples audit format to DB) or (b) wrapping both calls in an external 2PC (not available). The Gate 2 storage layer already uses this best-effort pattern; Gate 3 inherits it.
- The DTO returned by the RPC carries `workspace_id` from the **loaded row**, so audit binding is correct even though recording is best-effort.

**Future hardening.** If a specific Gate 3 event must be atomic, that one RPC can be extended to insert into `app_events` in the same transaction. Gate 3 ships with the best-effort-after-RPC pattern as default.

---

## 9. Why direct client DML on `contacts`/`customers` is denied

**Decision.** No `INSERT` / `UPDATE` / `DELETE` policy on either table. No `INSERT/UPDATE/DELETE` grant to `authenticated` or `anon`.

**Why.**
- All Gate 3 invariants (loaded-row authorization, trash blocked by active customer, restore uniqueness, actor identity validation) are implemented in the RPC + trigger layer. If a client could `update()` directly, none of those checks would run (some triggers do fire, but the loaded-row authz and best-effort `app_events` recording would be bypassed).
- It also removes a class of typed-error mistakes: clients cannot accidentally surface raw `23505` to users.
- Cost: clients re-read via RLS-scoped SELECT after a mutation. This is already the pattern Gate 2 storage uses.

---

## 10. Why row-derived authorization (not caller-supplied `workspace_id`)

**Decision.** Every RPC `SELECT ... FOR UPDATE`s the target row, derives `workspace_id` from the loaded row, and authorizes against it. Caller-supplied `workspace_id` is either rejected or required to match the derived value — but it is **never** the authorization source.

**Why.** Under service-role, the RPC will happily UPDATE any row by id if you authorize against caller input. An attacker who can call the server function (an authenticated user in `wsA`) could spoof `workspace_id: wsA.id` while supplying `contact_id` of a row in `wsB`. The server function would role-check against `wsA` (caller is admin there), pass, and the RPC would mutate `wsB`'s row. Row-derived authorization closes this entirely.

---

## Cross-cutting summary

| Threat | Mitigation | Test |
|--------|-----------|------|
| Audit bypass via direct DML | No write grants; no write policies | T1–T7, T13 |
| Cross-workspace spoofing | RPC derives `workspace_id` from loaded row | T79–T88 |
| Race: orphan customer on trashed contact | RPC locks contact `FOR UPDATE` | T64–T66, T98 |
| Race: duplicate active customer on restore | Trigger + RPC 23505 → typed error | T67–T68, T92 |
| Service-role write disguised as user | `_actor_user_id` required + non-NULL trigger | T54–T63 |
| Trash-state tampering by anon/auth | `_internal_is_service_context` guard | T42–T53 |
| Platform admin reads CRM by default | No RLS escape; RPC rejects without membership | T14–T18, T69–T72, T101 |
| PII leakage via `app_events` | Allow-listed metadata; regex scan | T19–T22, T78 |
| Constraint name leak to API | Error mapper translates `gate3.*` only | mapper covered in T-§9.16 |
| Split-transaction race regression | AST scan + per-mutation single-RPC test | T96, T99 |
| RPC granted to wrong role | Grant-introspection test | T97, T100 |

---

## Out of scope (Gate 3 security non-goals)

- ❌ Audited platform-admin CRM access (future dedicated RPC).
- ❌ Hard delete / purge sweeper (future hardening gate).
- ❌ Consent / DNC flags.
- ❌ Merge / dedupe workflow.
- ❌ Storage policy changes.
- ❌ Billing / AI / PDF surfaces.

Anything outside this list that touches CRM data needs a fresh plan-first / review-first cycle per the workspace knowledge contract.

---

## v7 security delta (post-SQL/RPC review)

No security posture changes. v7 fixes are SQL-correctness and
deadlock-avoidance; the security guarantees from v6 remain unchanged:

- `service_role`-only execution on every `public.server_gate3_*` RPC.
- Service-context-only trash-field mutation, via `private._internal_is_service_context()`.
- Loaded-row authorization (caller-supplied `workspace_id` is advisory).
- No platform-admin CRM escape hatch in any RLS policy or RPC.
- PII-safe `app_events` metadata (event names patched in v7 to match the
  Gate 2 reality, but the allow-list and PII rule are unchanged).
- Public RPC wrappers now return `jsonb` (not a `private.*` composite), which
  also removes the minor surface of leaking an internal type name to clients.

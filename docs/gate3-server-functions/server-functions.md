# Gate 3 — TanStack Server Functions (REVIEW-ONLY)

Status: **review-only**. No TypeScript implemented. Pairs with `rpc-contracts.md` and `docs/gate3-migrations/0028_gate3_rpcs.sql`.

## File layout (planned for sub-gate 3D)

```
src/lib/
├── contacts.functions.ts     # contact.create / update / trash / restore
├── contacts.server.ts        # phone normalizer, Zod schemas, error mapper, recordEventBestEffort caller
├── customers.functions.ts    # customer.create / update / changeStatus / assign / trash / restore
└── customers.server.ts       # Zod schemas, error mapper
```

`*.functions.ts` are client-importable thin wrappers (createServerFn). `*.server.ts` hold server-only helpers and never appear in the client bundle (filename pattern blocks them).

## Common wrapper shape

```ts
// pseudo-canonical shape, NOT to be copied verbatim into src/ yet

export const contactCreate = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((raw) => ContactCreateInput.parse(raw))   // Zod
  .handler(async ({ data, context }) => {
    const { userId } = context;                              // from requireSupabaseAuth
    const normalized = normalizePhoneTr(data);               // server-only helper

    // EXACTLY ONE RPC CALL. No .from('contacts').select()/insert()/update()/delete().
    const { data: dto, error } = await supabaseAdmin.rpc("server_gate3_contact_create", {
      _actor_user_id: userId,
      _workspace_id:  data.workspace_id,
      _payload:       normalized,
    });

    if (error) throw mapGate3Error(error);                   // gate3.* -> typed API error
    await recordEventBestEffort({                            // best-effort, AFTER RPC
      workspace_id: dto.workspace_id,
      actor_user_id: userId,
      event_type:   dto.event_type,
      subject_type: "contact",
      subject_id:   dto.row_id,
      metadata:     dto.metadata,                            // already allow-listed by RPC
    });
    return { row_id: dto.row_id };                           // non-PII DTO to caller
  });
```

## No-split-transaction checklist (per server function)

Every Gate 3 mutation server function MUST satisfy:

- [ ] Handler body contains **exactly one** `supabaseAdmin.rpc('server_gate3_*', ...)` call.
- [ ] Handler body contains **zero** of:
  - `supabaseAdmin.from('contacts').(select|insert|update|delete|upsert)(...)`
  - `supabaseAdmin.from('customers').(select|insert|update|delete|upsert)(...)`
- [ ] `_actor_user_id` argument equals `context.userId` from `requireSupabaseAuth`. Never an arbitrary string.
- [ ] `workspace_id`, if forwarded from input, is **advisory only**. The RPC rejects on mismatch; the server fn does not pre-check it against caller's session.
- [ ] `recordEventBestEffort` is called **after** the RPC succeeds. Failures from it are logged but do not fail the mutation.
- [ ] Error mapper translates raised `gate3.*` codes to stable HTTP responses (e.g. `403` for `gate3.forbidden`, `404` for `gate3.row_not_found`, `409` for `gate3.active_customer_already_exists` and `gate3.contact_has_active_customer`). Constraint names are never surfaced to the API caller.
- [ ] Zod errors surface as `400` without echoing user-supplied PII into the error message.
- [ ] No `try { ... } catch { return ok }` swallowing of `gate3.*` errors.
- [ ] Static AST scan (test T99) covers this file.

## Zod input schemas (sketch)

```ts
const ContactCreateInput = z.object({
  workspace_id: z.string().uuid(),
  kind:         z.enum(["person","company"]).default("person"),
  first_name:   z.string().min(1).max(100).optional(),
  last_name:    z.string().min(1).max(100).optional(),
  company_name: z.string().min(1).max(200).optional(),
  primary_email: z.string().email().max(254).optional(),
  primary_phone_raw: z.string().max(64).optional(),
});

const ContactUpdateInput = z.object({
  contact_id: z.string().uuid(),
  workspace_id: z.string().uuid().optional(),   // advisory only
  /* partial fields, each optional */
});

const ContactTrashInput   = z.object({ contact_id: z.string().uuid(), reason: TrashReason });
const ContactRestoreInput = z.object({ contact_id: z.string().uuid() });

const CustomerCreateInput = z.object({
  contact_id: z.string().uuid(),
  workspace_id: z.string().uuid().optional(),  // advisory; RPC will reject on mismatch
  status: CustomerStatus.optional(),
  source: CustomerSource.optional(),
  channel: z.string().max(100).optional(),
  assigned_to: z.string().uuid().optional(),
  account_owner_user_id: z.string().uuid().optional(),
});
const CustomerUpdateInput        = z.object({ customer_id: z.string().uuid(), /* source/channel/account_owner only */ });
const CustomerChangeStatusInput  = z.object({ customer_id: z.string().uuid(), to_status: CustomerStatus });
const CustomerAssignInput        = z.object({ customer_id: z.string().uuid(), assigned_to: z.string().uuid().nullable() });
const CustomerTrashInput         = z.object({ customer_id: z.string().uuid(), reason: TrashReason });
const CustomerRestoreInput       = z.object({ customer_id: z.string().uuid() });
```

## Error mapper (sketch)

```ts
function mapGate3Error(e: PostgrestError | Error): ApiError {
  const msg = (e as any).message ?? "";
  if (msg.startsWith("gate3.row_not_found"))                 return apiErr(404, "ROW_NOT_FOUND");
  if (msg.startsWith("gate3.row_is_trashed"))                return apiErr(409, "ROW_IS_TRASHED");
  if (msg.startsWith("gate3.row_already_trashed"))           return apiErr(409, "ROW_ALREADY_TRASHED");
  if (msg.startsWith("gate3.row_not_trashed"))               return apiErr(409, "ROW_NOT_TRASHED");
  if (msg.startsWith("gate3.forbidden"))                     return apiErr(403, "FORBIDDEN");
  if (msg.startsWith("gate3.workspace_id_mismatch"))         return apiErr(400, "WORKSPACE_MISMATCH");
  if (msg.startsWith("gate3.workspace_id_required"))         return apiErr(400, "WORKSPACE_REQUIRED");
  if (msg.startsWith("gate3.actor_field_required"))          return apiErr(500, "INTERNAL");  // server-fn bug
  if (msg.startsWith("gate3.contact_not_found"))             return apiErr(404, "CONTACT_NOT_FOUND");
  if (msg.startsWith("gate3.contact_is_trashed"))            return apiErr(409, "CONTACT_IS_TRASHED");
  if (msg.startsWith("gate3.contact_workspace_mismatch"))    return apiErr(400, "CONTACT_WORKSPACE_MISMATCH");
  if (msg.startsWith("gate3.contact_has_active_customer"))   return apiErr(409, "CONTACT_HAS_ACTIVE_CUSTOMER");
  if (msg.startsWith("gate3.active_customer_already_exists"))return apiErr(409, "DUPLICATE_ACTIVE_CUSTOMER");
  if (msg.startsWith("gate3.assigned_to_not_member"))        return apiErr(400, "ASSIGNEE_NOT_MEMBER");
  if (msg.startsWith("gate3.account_owner_not_member"))      return apiErr(400, "ACCOUNT_OWNER_NOT_MEMBER");
  if (msg.startsWith("gate3.active_row_invariant_violation"))return apiErr(500, "INTERNAL");
  if (msg.startsWith("gate3.trashed_row_invariant_violation"))return apiErr(500, "INTERNAL");
  return apiErr(500, "INTERNAL");
}
```

## `recordEventBestEffort` invariant

- Called only after RPC success.
- Inputs come from the DTO returned by the RPC — `workspace_id` is the **loaded-row** workspace, never caller-supplied.
- `metadata` is the allow-listed object from the DTO. The server fn does NOT add free-form fields.
- Failure is logged with `console.error(...)` and swallowed. The mutation result is unaffected.

## Per-function summaries

| Server fn | RPC called | Method | Min role | Notes |
|-----------|-----------|--------|----------|-------|
| `contact.create`       | `server_gate3_contact_create`       | POST | agent | Phone normalizer runs server-fn-side before RPC |
| `contact.update`       | `server_gate3_contact_update`       | POST | agent | Loaded-row authz; immutable fields excluded |
| `contact.trash`        | `server_gate3_contact_trash`        | POST | admin | Blocked if any active customer references contact |
| `contact.restore`      | `server_gate3_contact_restore`      | POST | admin | Clears all three trash fields |
| `customer.create`      | `server_gate3_customer_create`      | POST | agent | Workspace derived from referenced contact |
| `customer.update`      | `server_gate3_customer_update`      | POST | agent | source/channel/account_owner only |
| `customer.changeStatus`| `server_gate3_customer_change_status` | POST | agent | Status enum (§2.3) |
| `customer.assign`      | `server_gate3_customer_assign`      | POST | agent | Membership enforced by trigger |
| `customer.trash`       | `server_gate3_customer_trash`       | POST | admin | 30-day `purge_after` |
| `customer.restore`     | `server_gate3_customer_restore`     | POST | admin | Rejected if linked contact is trashed |

## What is NOT in the server-function layer

- ❌ Direct `.from('contacts'|'customers').<verb>(...)` mutations.
- ❌ End-user authorization checks (the RPC owns these — but the server fn may rate-limit / quota-check before calling).
- ❌ PII echoed in error messages.
- ❌ `auth.uid()` calls — `_actor_user_id` always comes from `context.userId`.
- ❌ Reading `app_events` directly (use existing helpers).
- ❌ Any business logic that should live in the DB (e.g. computing `display_name`).

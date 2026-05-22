# Architecture Overview

## Stack

- **Frontend / SSR framework:** TanStack Start v1 (React 19, Vite 7).
- **Language:** TypeScript (strict).
- **Runtime:** Cloudflare Workers (with `nodejs_compat`).
- **Styling:** Tailwind CSS v4, shadcn/ui components.
- **State / data:** TanStack Query + TanStack Router.
- **Backend:** Supabase (Postgres + Auth + Storage).
- **Server-side logic:** TanStack `createServerFn` — NOT Supabase Edge
  Functions. Edge functions are reserved for true external-webhook cases
  that must live on a Supabase URL.
- **AI:** Lovable AI Gateway (`LOVABLE_API_KEY`), models from the
  supported list (Gemini, GPT-5 family).
- **Dev environment:** Lovable for previews, code generation, chat-driven
  edits. GitHub sync optional for local development.

## Where the boundary lives

```
Browser
   │  (publishable key only, RLS applies)
   ▼
TanStack Start (Cloudflare Worker)
   ├── src/routes/**            ← pages, loaders
   ├── src/lib/*.functions.ts   ← createServerFn entry points
   │      ├─ requireSupabaseAuth (runs as the user)
   │      └─ supabaseAdmin       (service-role, bypasses RLS)
   └── src/routes/api/public/** ← server routes (webhooks, cron)
   │
   ▼
Supabase
   ├── auth.users
   ├── public.* tables (RLS on every user-data table)
   ├── private.* schema (helpers, triggers — no client EXECUTE)
   ├── public.server_* RPCs (service-role only, _actor_user_id explicit)
   └── storage buckets (3 private + 1 public)
```

## Service-role RPC pattern

The current authoritative write path for protected resources is:

```
component → useServerFn(myAction) → createServerFn(.middleware(requireSupabaseAuth))
         → supabaseAdmin.rpc('server_gate3_xxx', { _actor_user_id: userId, ... })
         → private._internal_gate3_xxx(...) (SECURITY DEFINER, search_path='')
```

Rules:
- The `public.server_*` wrapper is the only client-visible RPC surface.
- It is granted EXECUTE to `service_role` only — `authenticated` cannot
  call it directly.
- `_actor_user_id` is **passed in explicitly** by the server function
  after `requireSupabaseAuth` validates it. The RPC body never calls
  `auth.uid()` (the call comes in over service-role and would return
  NULL anyway).
- Authorization is enforced inside the `private._internal_*` function
  using helper checks (`_internal_is_workspace_member`,
  `_internal_has_min_workspace_role`, `_internal_is_platform_admin`).
- All `SECURITY DEFINER` functions use `set search_path = ''` and fully
  qualify every object reference.

## Tenant boundary model

- **`auth.users`** — Supabase-managed.
- **`public.profiles`** — one per auth user, immutable except for
  `display_name`, `locale`, `timezone`.
- **`public.workspaces`** — tenant unit. One personal workspace
  auto-created per signup via `on_auth_user_created` trigger.
- **`public.workspace_members`** — `(workspace_id, user_id, role)` with
  `workspace_role` enum (`viewer`, `agent`, `admin`, `owner`).
- **`public.platform_admins`** — global admin role, audited via
  `public.platform_admin_audit` (append-only).
- **Every CRM table has `workspace_id` as its primary tenant boundary.**
  RLS policies use `current_user_is_workspace_member(workspace_id)` or
  `current_user_has_min_workspace_role(workspace_id, _min)`.

## Owner-private vs workspace-shared

Some CRM rows are **owner-private** (the creating user is the only
non-admin member who can see them) on top of the workspace boundary —
notably the Talep / customer_requests direction. The workspace_id still
scopes the row, but row visibility is further narrowed by
`assigned_to` / creator semantics enforced in the RPC layer and RLS.

## Direct client DML posture

Clients (authenticated role) do **NOT** have INSERT / UPDATE / DELETE
on protected tables:
- `contacts`, `customers`, `customer_requests` and joins: writes only
  through `server_gate3_*` / `server_gate4a_*` RPCs (Gate 4A RPC pending
  apply).
- `app_events`: append-only via service-role only.
- `storage_upload_intents`, `rate_limit_counters`: no client access at all.
- `storage.objects`: private buckets gated by RLS helpers; writes only
  via signed upload URLs issued by server functions.

SELECT grants exist where read-via-RLS is intended (profiles, workspaces,
workspace_members, platform_admins, platform_admin_audit, app_events).

## Lovable Cloud vs own-Supabase

Today: Lovable Cloud managed Supabase. See `KNOWN_BLOCKERS.md` for why
we're moving to own-Supabase. The application code does not change — only
the connection target and ownership of the dashboard.

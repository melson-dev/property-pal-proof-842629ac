# Lovable Handoff Prompt — paste this as the FIRST message in the new project

You are inheriting a real-estate CRM codebase from another Lovable project.
**Do NOT execute anything, do NOT migrate, do NOT apply SQL, do NOT change
env vars, do NOT touch UI or TypeScript code until I explicitly confirm.**

Your first task is read-only: read every file in `docs/handoff/` in this
order and then summarize what you understood back to me. Do not propose
actions until I approve.

Reading order:

1. `docs/handoff/PROJECT_CONTEXT.md` — what the product is and who it's for.
2. `docs/handoff/ARCHITECTURE_OVERVIEW.md` — stack, runtime, server-fn boundary.
3. `docs/handoff/GATE_STATUS.md` — which gates are applied.
4. `docs/handoff/CURRENT_STATUS.md` — what works today, what's still wired-but-unverified.
5. `docs/handoff/KNOWN_BLOCKERS.md` — historical Cloud blockers and current rules.
6. `docs/handoff/SECURITY_INVARIANTS.md` — non-negotiable security rules.
7. `docs/handoff/DATABASE_MIGRATION_ORDER.md` — exact replay order for SQL.
8. `docs/handoff/SUPABASE_MIGRATION_PLAN.md` — how we got to own-Supabase.
9. `docs/handoff/TEST_EXPECTATIONS.md` — what "green" means.
10. `docs/handoff/ROADMAP.md` — what comes next.

Also skim:
- `.lovable/plan.md` — most recent approved plan.
- `docs/gate4a-rpc-migrations/README.md` — Gate 4A RPC context.

Hard constraints for your first response:

- Do NOT call `supabase--migration`, `supabase--insert`, `code--exec`
  against `psql`, `secrets--add_secret`, `secrets--update_secret`,
  `standard_connectors--connect`, or any tool that mutates state.
- Do NOT edit `src/integrations/supabase/*` files (Cloud/connector
  regenerates them).
- Do NOT start Gate 4B, Customer Memory, Activities, or properties work.
- Do NOT build UI or emit `customer_request.*` app_events until the
  Gate 4A TypeScript server functions exist and are end-to-end verified.

Reply with:
1. A short summary of the product, architecture, and current gate status
   (Gate 4A RPC is applied & verified on the own-Supabase proof DB).
2. A short note on the historical reason Gate 4A RPC was previously
   blocked on the old Lovable Cloud project.
3. The exact next step you understand we are about to take (Gate 4A
   server-function wiring), framed as a question for my approval.

Then stop and wait for me.


---

## HARD RULE — Do NOT Enable Lovable Cloud

This proof project is intentionally **NOT** on Lovable Cloud.

- Do **NOT** click or suggest "Enable Lovable Cloud".
- Do **NOT** generate Cloud-managed Supabase client/env files.
- The Supabase connection is via **Plus (+) → Connectors → Supabase**, pointing at the user's own Supabase project.
- The Supabase integration regenerates `src/integrations/supabase/client.ts`, `client.server.ts`, `auth-middleware.ts`, `auth-attacher.ts`, `types.ts`, and `.env` against the user-owned Supabase project.
- All SQL migrations are applied via `psql` directly against the user's Supabase project, in the order defined in `DATABASE_MIGRATION_ORDER.md`. Do NOT use the Lovable Cloud migration tool.
- Lovable's role: development, codegen, preview only.
- Supabase's role: DB, Auth, Storage — owned by the user.

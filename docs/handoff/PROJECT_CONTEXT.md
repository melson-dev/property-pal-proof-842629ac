# Project Context

## Product

Real-estate CRM intended to become a **sellable SaaS product**, not an
internal tool. Built solo-first with multi-tenant primitives already in
place from day 1 (workspaces, roles, RLS, audit log).

## Target users

- **Phase 1 (now):** solo real-estate consultants — one person, one
  workspace, owns all data.
- **Phase 2 (later):** small offices / teams — multiple agents per
  workspace, role-based access (viewer / agent / admin / owner), shared
  customers, assignment.
- **Phase 3 (later):** larger agencies / multi-office, plan-tier billing.

## Language posture

- **Code, file names, database objects, route names, enums, API
  contracts, internal identifiers, docs:** English.
- **User-facing UI copy:** may be Turkish for the initial target market.
  Use i18n keys, never hardcode visible strings.
- **Handoff/architecture/security docs:** English (this pack).

## Product direction (rough order)

1. **Contacts** — raw people in your network. ✅ shipped.
2. **Customers** — qualified contacts you're actively working with. ✅ shipped.
3. **Customer Requests (Talep)** — what a customer is looking for
   (location, budget, features). Schema + seed + app_events ✅ shipped;
   RPC layer ✅ applied & verified on own-Supabase proof DB (server
   functions + UI not yet wired; see `GATE_STATUS.md`).

4. **Properties (Gate 4B)** — listings you represent or know about.
5. **Matching** — surface properties that fit a customer request.
6. **Customer Memory** — per-customer durable notes / facts / preferences
   the agent and AI can reference.
7. **Activities** — calls, viewings, follow-ups, tasks.
8. **Documents** — generated PDFs (offers, contracts, viewing slips).
9. **Reporting** — pipeline, conversion, agent performance.
10. **Plan limits / billing** — when SaaS-ready.

Solo-first means every gate must work for a one-person workspace with
zero collaboration overhead, while not closing the door on team mode.

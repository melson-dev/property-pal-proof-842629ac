# Gate 4 — `app_events.metadata` Allow-list

> **SUPERSEDED for Gate 4A.** This document predates the canonical Gate
> 4A RPC pack. For Gate 4A `customer_request.*` event names and PII-safe
> metadata allow-list, see
> `docs/gate4a-rpc-migrations/0059_gate4a_server_function_contracts.md`
> and the README/invariants under `docs/gate4a-rpc-migrations/`. The
> canonical Gate 4A event types are:
> `customer_request.created`, `customer_request.updated`,
> `customer_request.visibility_changed`,
> `customer_request.status_changed`, `customer_request.trashed`,
> `customer_request.restored`, `customer_request.areas_set`,
> `customer_request.features_set`, `customer_request.vocab_set`.
> This file remains the canonical source for Gate 4B / 4-0 / future
> sub-gates only.



Status: **review only**. No SQL. No CHECK constraints applied yet. This
doc is owned by Gate 4 Security and is the canonical source for what may
or may not appear in `app_events.metadata` for any Gate-4 event type.
The CHECK constraint that enforces this lands with Gate 4A (Talep) and
Gate 4B (Properties) migrations — not in Gate 4-0.

Scope: events emitted by Gate 4A (Customer Request / Talep), Gate 4B
(Properties), and Gate 4-0 (shared vocabulary admin events). Gate 4C
(Memory) and Gate 4D (Sharing) extend this doc when they ship.

---

## 1. Operating rules

1. `app_events.metadata` is a `jsonb` audit field, not a data sink. It
   answers "what happened" at a high level. It must never replay the row.
2. Every event type has an **explicit allow-list of metadata keys**.
   Anything not on the list is forbidden, even if it looks harmless.
3. Forbidden keys (§3) must never appear, in any event type, under any
   spelling or nested path.
4. Enforcement layers (all required before Gate 4A/4B close):
   - **CHECK constraint** on `app_events` per `event_type` mapping
     `metadata` to the per-event allow-list (lands with 4A/4B).
   - **Static test** scanning every RPC body for forbidden-key literals
     in any `jsonb_build_object(...)` / `to_jsonb(...)` passed to the
     event writer.
   - **Code-review checklist** item: "does this PR add a new event_type
     or new metadata key? if yes, this doc updated?"
5. Workspace/owner/visibility identifiers are allowed and required for
   audit triage. PII payload is not.
6. Trash/restore `reason` strings are allowed but capped at 200 chars
   and scrubbed of any `@`, `+` followed by digits, or 6+ consecutive
   digits before write (e.g. emails / phone-like strings) — the scrub
   happens server-side in the RPC, not in the CHECK.

---

## 2. Allowed-by-default keys (any Gate 4 event)

These keys are always permitted because they are identifiers / audit
metadata, not PII:

- `actor_user_id` (uuid)
- `workspace_id` (uuid)
- `resource_type` (text enum, e.g. `customer_request`, `property`,
  `area`, `feature_tag`)
- `resource_id` (uuid)
- `owner_user_id` (uuid)
- `visibility` (`private` | `workspace`)
- `prev_status`, `next_status` (text enum values, **never** free text)
- `reason` (text ≤ 200 chars, scrubbed per §1.6) — trash/restore only
- `changed_field_names` (text[] of column names only — **never** values)
- `event_version` (smallint, schema versioning)

Any other key requires explicit listing in §4.

---

## 3. Globally forbidden keys (every event type, every gate)

These keys (and any nested object containing equivalent data) are
forbidden everywhere. The static scan must fail if any of these names
appear inside an event metadata builder.

PII:
- `malik_name`, `malik_phone_e164`, `malik_phone`, `malik_email`,
  `malik_relationship_note`, `malik_negotiation_note`
- `phone`, `phone_e164`, `email`, `display_name`, `full_name`,
  `first_name`, `last_name`, `company_name`
- `address_text`, `address`, `street`, `building_no`, `apartment_no`,
  `postal_code`, `lat`, `lng`, `latitude`, `longitude`

Financials / sensitive numerics:
- `price`, `expected_price`, `asking_price`, `negotiated_price`,
  `budget_min`, `budget_max`, `budget`

Talep sensitive payload:
- `must_have_feature_ids`, `unwanted_feature_ids`,
  `must_have_features`, `unwanted_features`,
  `preferred_area_ids`, `unwanted_area_ids`,
  `purpose`, `floor_preference`, `building_age_buckets`,
  `move_in_by`, `next_followup_at`, `last_contacted_at`,
  `room_count` (array form on Talep is sensitive in aggregate),
  `min_area_sqm`, `max_area_sqm`

Narrative / free text:
- `notes`, `description`, `comment`, `internal_comment`, `summary`,
  `ai_summary`, `journal`, `body`, `text`, `message`,
  `negotiation_history`, `viewing_notes`

Raw row dumps / generic payload envelopes:
- `row`, `before`, `after`, `old`, `new`, `payload`, `input`, `output`,
  `patch`, `record`, `data` (use `changed_field_names` instead).

AI surfaces:
- `prompt`, `completion`, `ai_summary`.

Financials (restated for emphasis):
- `price`, `expected_price`, `asking_price`, `negotiated_price`,
  `rent`, `deposit`, `budget`, `budget_min`, `budget_max`.

> r4 note: this list is the authoritative forbidden set referenced by
> the planning pack r4 §F and the Gate 4-0 SQL plan r4 §6 (test V-E1).
> Gate 4-0 does not modify the `app_events` CHECK; the CHECK enforcing
> this list lands with Gate 4A/4B.

Auth / secrets (defense in depth, not Gate-4-specific):
- `password`, `token`, `access_token`, `refresh_token`, `secret`,
  `api_key`, `service_role_key`, `cookie`, `authorization`.

---

## 4. Per-event allow-lists (Gate 4 events)

Event types are namespaced `{resource_type}.{verb}`. Every Gate 4 event
inherits §2 by default; the table below lists **additional** keys
permitted for that specific event. If a key is not in §2 and not
listed here, it is forbidden.

### 4.1 Shared vocabulary (Gate 4-0)

| event_type                 | Additional allowed keys                | Notes |
|----------------------------|-----------------------------------------|-------|
| `area.create`              | `level` (enum), `parent_id`, `slug`     | Admin-only write. |
| `area.update`              | `level`, `parent_id`, `slug`            | `changed_field_names` mandatory. |
| `area.deprecate`           | `reason` (scrubbed)                     | Soft delete only. |
| `feature_tag.create`       | `slug`, `category`                      | Admin-only write. |
| `feature_tag.update`       | `slug`, `category`                      | `changed_field_names` mandatory. |
| `feature_tag.deprecate`    | `reason` (scrubbed)                     | Soft delete only. |

### 4.2 Customer Request / Talep (Gate 4A)

| event_type                    | Additional allowed keys                                   | Notes |
|-------------------------------|-----------------------------------------------------------|-------|
| `customer_request.create`     | `customer_id`, `op_type`, `property_type`, `priority`, `currency` | **No** budget, areas, features, purpose, follow-up. `currency` is allowed because it's a 3-letter enum, not a value. |
| `customer_request.update`     | `changed_field_names`                                     | Field **names** only, never values. |
| `customer_request.change_status` | `prev_status`, `next_status`, `reason` (optional, scrubbed) | |
| `customer_request.trash`      | `reason` (scrubbed)                                       | |
| `customer_request.restore`    | (none beyond §2)                                          | |

### 4.3 Properties (Gate 4B) — v4 canonical

Canonical past-tense event names (locked by Gate 4B planning v4 §2.7 / §9).
The stale verbs `property.create`, `property.update`,
`property.change_visibility`, `property.trash`, `property.restore` are
**removed** and MUST NOT be used. Metadata is conservative and PII-light.

| event_type                       | Additional allowed keys                         | Notes |
|----------------------------------|-------------------------------------------------|-------|
| `property.created`               | (none beyond §2)                                | `subject_id` carries the row. **No** `price`, `address_text`, `area_id`/area names, `owner_contact_id`/owner names, `completeness_score`, raw payloads, row diffs. |
| `property.updated`               | `changed_fields`                                | Field **names** only, never values. No row diff, no before/after pair. Key is `changed_fields` (matches `0077` RPC DTO and `src/lib/app-events.server.ts` allow-list). |
| `property.status_changed`        | `from_slug`, `to_slug`                          | `property_status` slugs only (`active`/`passive`/`sold`/`rented`/`archived`). Unknown slugs are dropped by the TS sanitizer; the RPC also redacts via the `slug_redacted` sentinel which is dropped before insert. |
| `property.visibility_changed`    | `from`, `to`                                    | Optional event; emitted only when `set_visibility` is called. `visibility` enum only. UI never calls this in v1. |
| `property.trashed`               | `reason` (scrubbed, `trash_reason` enum)        | Reuses Gate 3 / Gate 4A `public.trash_reason` enum. |
| `property.restored`              | (none beyond §2)                                | |

Explicitly forbidden in any `property.*` metadata (restates §3 for
emphasis; CHECK + static scan must reject):

- `price`, `currency_code` paired with price, raw monetary values
- `address_text`, `area_id`, area names, geographic identifiers
- `owner_contact_id`, owner contact names / phones / emails
- `title` or any free-form user text
- raw row payloads, JSON diffs, before/after pairs
- `no_op`, `slug_redacted` — RPC control sentinels; the TS sanitizer
  must drop these before calling `recordEventBestEffort`, and `updated`
  events whose DTO carries `no_op:true` must not be emitted at all.
- `completeness_score` — removed from the v4 allow-list; only re-add if
  a separately approved Gate 4B sub-scope reintroduces it with its own
  review.

### 4.4 Reserved for later gates (not enabled in Gate 4)

Listed so future PRs don't silently introduce keys without updating
this doc:

- `customer_memory.*` (Gate 4C) — `slot_name` (enum) allowed; slot
  *values* and `ai_summary` content forbidden.
- `property_memory.*` (Gate 4C) — same shape as customer_memory.
- `resource_share.create` / `accept` / `revoke` (Gate 4D) —
  `resource_type`, `resource_id`, `permission`, `status`,
  `shared_with_email_hash` (sha256 hex, **never** raw email).
- `activity.*` (Gate 5) — to be defined when Gate 5 opens, with its
  own narrative-safety model.

---

## 5. Hash-not-store rule for emails

When 4D ships, `shared_with_email` is required functionally but must
**not** land in `app_events.metadata` as raw text. The event writer
hashes the lowercased email with SHA-256 and stores
`shared_with_email_hash`. Raw email lives only on the
`resource_shares` row, where it is protected by RLS.

---

## 6. Test scaffolding (lands with 4A/4B)

- **AE-1**: every Gate 4 RPC, scanned for `jsonb_build_object` /
  `to_jsonb` calls passed to the event writer, must use only keys
  listed in §2 + the per-event row in §4.
- **AE-2**: every Gate 4 RPC scanned for any forbidden-key literal
  from §3 in any string position.
- **AE-3**: CHECK constraint on `app_events`: for each known
  `event_type`, `metadata ?| forbidden_keys` is false.
- **AE-4**: integration test — calling each `create` / `update` /
  `change_*` / `trash` / `restore` RPC produces an `app_events` row
  whose `metadata` keys are a subset of the per-event allow-list.
- **AE-5**: scrub test — `reason` strings containing `@`, `+digits`,
  or 6+ consecutive digits are rejected or scrubbed before insert.

---

## 7. Change-control

- Adding an event type: PR must update §4 and add an AE-4 test.
- Adding a key to an existing event: PR must update §4, add a
  justification line, and re-run AE-1/AE-2.
- Removing a key: allowed without version bump (audit data only).
- Renaming a key: counts as add + remove; bump `event_version`.

This doc and the CHECK constraint are co-owned by Gate 4 Security and
the gate owner shipping the change.

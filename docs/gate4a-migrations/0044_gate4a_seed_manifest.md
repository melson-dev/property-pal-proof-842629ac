# Gate 4A — Seed Manifest (review only, not applied)

This is a **seed plan**, not a schema migration. Seeds are applied in a separate
seed/admin PR after Gate 4A schema lands. No INSERTs run as part of the Gate 4A
schema migrations (0040–0043).

## Scope

Seed only the `customer_request_status` vocabulary terms required by Gate 4A.
Do NOT seed `property_type`, `room_count`, `purpose`, `building_age_bucket`,
or `floor_preference` here — those belong to the Gate 4-0 seed PR.

## Initial `customer_request_status` slugs

| slug        | label_key                  | sort_order | notes               |
|-------------|----------------------------|-----------:|---------------------|
| `open`      | `customer_request_status.open`      | 10 | default for new requests |
| `paused`    | `customer_request_status.paused`    | 20 | temporarily on hold      |
| `fulfilled` | `customer_request_status.fulfilled` | 30 | terminal (positive)      |
| `cancelled` | `customer_request_status.cancelled` | 40 | terminal (negative)      |

All four start with `deprecated_at IS NULL`.

## Writer

Seeded by the **approved Gate 1 private platform-admin seed helper** under the
service-role context (same pattern referenced by the Gate 4-0 seed plan). No
public RPC. No client-side seeding. No `public.is_platform_admin` reliance.

## Application defaults

- New rows in `public.customer_requests` MUST be created via the Gate 4A create
  RPC, which resolves the default `status_term_id` by looking up
  `vocabulary_terms WHERE category='customer_request_status' AND slug='open'
   AND deprecated_at IS NULL` and inserting that id. The DB does NOT carry a
  literal default for `status_term_id`; it is enforced as `NOT NULL` and the
  RPC supplies it.

## Deprecation semantics

- Deprecating a status (setting `deprecated_at`) MUST NOT auto-mutate existing
  rows that already carry it. The `tg_customer_requests_validate_status`
  trigger only blocks **new assignments** of deprecated terms (see 0041).

## Ordering

1. Apply Gate 4A schema migrations 0040 → 0043.
2. Run this seed (separate PR).
3. Only then is the create RPC functional end-to-end.

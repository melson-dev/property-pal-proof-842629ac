# Gate 4A — app_events Event Types & Metadata Allow-List (review only)

This document specifies the new `customer_request.*` event types and the
strict, PII-safe metadata allow-list. The `app_events.event_type` CHECK
constraint is **not** altered in 0040–0043; the CHECK update is a separate
small migration that lands together with the Gate 4A SQL set in this PR's
final state (file index `0045` reserved). It must add **only** the event
types listed below and remove nothing.

## Event types (Gate 4A additions)

- `customer_request.created`
- `customer_request.updated`
- `customer_request.visibility_changed`
- `customer_request.status_changed`
- `customer_request.trashed`
- `customer_request.restored`
- `customer_request.areas_set`
- `customer_request.features_set`
- `customer_request.vocab_set`  *(single event covering property_type / room_count / purpose / building_age_bucket / floor_preference; specific field name carried in metadata as `field`)*

## Metadata allow-list (strict)

**Rule:** counts and field names only. No data values. The only vocabulary
value permitted is the `customer_request_status` slug, and only on
`status_changed` events.

| Key                   | Type      | Allowed on events                                  | Notes |
|-----------------------|-----------|-----------------------------------------------------|-------|
| `request_id`          | uuid      | all                                                | required on all |
| `customer_id`         | uuid      | `created`, `trashed`, `restored`                   | linkage only |
| `visibility_from`     | enum      | `visibility_changed`                               | `public.visibility` value |
| `visibility_to`       | enum      | `visibility_changed`, `created`                    | `public.visibility` value |
| `status_from_slug`    | text      | `status_changed`                                   | `customer_request_status` slug only |
| `status_to_slug`      | text      | `status_changed`, `created`                        | `customer_request_status` slug only |
| `field`               | text      | `vocab_set`                                        | one of: `property_type`, `room_count`, `purpose`, `building_age_bucket`, `floor_preference` |
| `count_added`         | int (≥0)  | `areas_set`, `features_set`, `vocab_set`           | count only |
| `count_removed`       | int (≥0)  | `areas_set`, `features_set`, `vocab_set`           | count only |
| `count_total`         | int (≥0)  | `areas_set`, `features_set`, `vocab_set`           | optional |
| `trash_reason`        | enum      | `trashed`                                          | `public.trash_reason` value |
| `changed_fields`      | text[]    | `updated`                                          | column names only (e.g. `["budget_min","budget_max"]`); NEVER values |

## Explicitly forbidden in metadata

- `budget_min`, `budget_max`, any numeric budget value
- `currency_code`, `op_type`, or any Talep enum value other than `visibility`/`trash_reason`/the allowed status slug
- `min_gross_sqm`, `max_gross_sqm`, any numeric area-size value
- area IDs / names / slugs (count only)
- feature_tag IDs / labels / slugs (count only)
- vocabulary term IDs / labels / slugs for property_type / room_count / purpose / building_age_bucket / floor_preference (count only)
- contact / customer names, phone numbers, email addresses
- any free text, description, summary, ai_summary, note
- raw row dumps, full payloads, JSON diffs of values

## Writer responsibility

All `customer_request.*` events are emitted by service-role RPCs only (see
0046_rpc_contracts.md). RPCs MUST construct event metadata as a literal
allow-listed JSON object; they MUST NOT splat the input payload.

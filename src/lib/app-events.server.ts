// SERVER-ONLY. Imports the service-role client.
// Never include signed_upload_url, signed read url, token, or provider response body
// in thrown errors, logs, events, or test snapshots.
import { supabaseAdmin } from '@/integrations/supabase/client.server';

export type EventType =
  | 'storage.upload_init'
  | 'storage.signed_url_issued'
  | 'storage.upload_validated'
  | 'storage.delete'
  | 'storage.cleanup_temp'
  // Gate 3 — Contacts & Customers. Metadata allow-lists are PII-safe by design.
  // changed_fields is reserved as field-names-only (string[]); contacts.server.ts
  // and customers.server.ts apply the per-field-name filter before insert.
  | 'contact.created'
  | 'contact.updated'
  | 'contact.trashed'
  | 'contact.restored'
  | 'customer.created'
  | 'customer.updated'
  | 'customer.status_changed'
  | 'customer.assigned'
  | 'customer.trashed'
  | 'customer.restored'
  // Gate 4A — Customer Requests / Talep. Metadata allow-lists are PII-safe
  // by design. The customer-requests.server.ts sanitizer narrows values to
  // approved enum members and drops sentinels (no_op, slug_redacted) before
  // calling recordEventBestEffort.
  | 'customer_request.created'
  | 'customer_request.updated'
  | 'customer_request.visibility_changed'
  | 'customer_request.status_changed'
  | 'customer_request.trashed'
  | 'customer_request.restored'
  | 'customer_request.areas_set'
  | 'customer_request.features_set'
  | 'customer_request.vocab_set'
  // Gate 4B — Properties / Mülk. Metadata allow-lists are PII-safe by design.
  // properties.server.ts sanitizer narrows values to approved enum members
  // and drops sentinels (no_op, slug_redacted) before recordEventBestEffort.
  | 'property.created'
  | 'property.updated'
  | 'property.status_changed'
  | 'property.visibility_changed'
  | 'property.trashed'
  | 'property.restored';


const METADATA_ALLOWLIST: Record<EventType, ReadonlyArray<string>> = {
  'storage.upload_init': ['bucket_id', 'object_key', 'expected_mime', 'expected_size_bytes'],
  'storage.signed_url_issued': ['bucket_id', 'object_key', 'ttl_seconds'],
  'storage.upload_validated': ['bucket_id', 'object_key', 'size', 'mime'],
  'storage.delete': ['bucket_id', 'object_key'],
  'storage.cleanup_temp': ['deleted_objects', 'expired_intents', 'validated_reaped'],
  // Gate 3 events — keys come from the RPC DTO. The allow-list filter drops any
  // unknown key, and the contacts/customers server modules sanitize the values
  // (changed_fields = field names only; assignment = uuid-or-null only).
  'contact.created': ['kind'],
  'contact.updated': ['changed_fields'],
  'contact.trashed': ['reason'],
  'contact.restored': [],
  'customer.created': [],
  'customer.updated': ['changed_fields'],
  'customer.status_changed': ['from', 'to'],
  'customer.assigned': ['assigned_to_present'],
  'customer.trashed': ['reason'],
  'customer.restored': [],
  // Gate 4A — canonical metadata allow-list (mirrors 0059 § Metadata allow-list).
  // The customer-requests.server.ts sanitizer also drops sentinel keys
  // (no_op, slug_redacted) and validates value shapes before this filter runs.
  'customer_request.created': [],
  'customer_request.updated': ['changed_fields'],
  'customer_request.visibility_changed': ['from', 'to'],
  'customer_request.status_changed': ['from_slug', 'to_slug'],
  'customer_request.trashed': ['reason'],
  'customer_request.restored': [],
  'customer_request.areas_set': ['preferred_count', 'excluded_count'],
  'customer_request.features_set': ['required_count', 'excluded_count'],
  'customer_request.vocab_set': ['category', 'count'],
  // Gate 4B — properties. Sanitizer in properties.server.ts narrows
  // values to enums and drops sentinels (no_op, slug_redacted) before
  // this second-layer key filter runs.
  'property.created': [],
  'property.updated': ['changed_fields'],
  'property.status_changed': ['from_slug', 'to_slug'],
  'property.visibility_changed': ['from', 'to'],
  'property.trashed': ['reason'],
  'property.restored': [],
};


export type RecordEventArgs = {
  event_type: EventType;
  workspace_id: string | null;
  actor_user_id: string | null;
  subject_type?: string | null;
  subject_id?: string | null;
  metadata?: Record<string, unknown>;
};

function buildRow(args: RecordEventArgs) {
  const allowed = METADATA_ALLOWLIST[args.event_type];
  const filtered: Record<string, unknown> = {};
  if (args.metadata) {
    for (const k of allowed) {
      if (k in args.metadata) filtered[k] = args.metadata[k];
    }
  }
  // CRITICAL: never include signed_url, url, token, authorization, ip,
  // user_agent_raw, or anything not on the allow-list.
  return {
    event_type: args.event_type,
    workspace_id: args.workspace_id,
    actor_user_id: args.actor_user_id,
    subject_type: args.subject_type ?? null,
    subject_id: args.subject_id ?? null,
    metadata: filtered as never,
  };

}

/**
 * STRICT: throws on insert failure. Use ONLY for bearer-issuing operations
 * (signed upload/read URL responses). Caller MUST perform compensating
 * cleanup and MUST NOT return the bearer credential when this throws.
 */
export async function recordEventStrict(args: RecordEventArgs): Promise<void> {
  const { error } = await supabaseAdmin.from('app_events').insert(buildRow(args));
  if (error) throw new Error(`audit_insert_failed:${args.event_type}`);
}

/**
 * BEST-EFFORT: never throws. Use for non-bearer lifecycle events.
 */
export async function recordEventBestEffort(args: RecordEventArgs): Promise<void> {
  try {
    const { error } = await supabaseAdmin.from('app_events').insert(buildRow(args));
    if (error) console.error('[audit] best-effort insert failed', args.event_type, error.message);
  } catch (e) {
    console.error('[audit] best-effort insert threw', args.event_type, (e as Error)?.message);
  }
}

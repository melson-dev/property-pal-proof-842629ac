// Gate 3D — Contacts server-only handlers.
//
// SERVER-ONLY. Imports the service-role client. Never reachable from client
// bundles (filename suffix .server.ts is blocked by Vite import-protection).
//
// Invariants (asserted by tests/contacts.functions-static.test.ts):
//   - Each handler performs EXACTLY ONE supabaseAdmin.rpc('server_gate3_*', ...) call.
//   - No supabaseAdmin.from('contacts'|'customers').<insert|update|delete|upsert>(...).
//   - _actor_user_id always equals userId (from requireSupabaseAuth context).
//   - Only logGate3Error / logGate3Warn used for logging. No raw console.*.
//   - recordEventBestEffort is called AFTER the RPC succeeds and ONLY with
//     allow-listed metadata derived from the DTO.

import { supabaseAdmin } from '@/integrations/supabase/client.server';
import { recordEventBestEffort, type EventType } from './app-events.server';
import { mapGate3Error, Gate3ApiError } from './gate3-errors.server';
import { logGate3Error, logGate3Warn } from './gate3-log.server';
import {
  CONTACT_MUTABLE_FIELDS,
  type ContactCreateInput,
  type ContactUpdateInput,
  type ContactTrashInput,
  type ContactRestoreInput,
} from './gate3.schemas';

type RpcDto = {
  row_id: string;
  workspace_id: string;
  event_type: string;
  metadata: Record<string, unknown>;
};

type Ctx = { userId: string; correlationId?: string };

const CONTACT_FIELD_NAME = /^[a-z_][a-z0-9_]{0,63}$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CONTACT_FIELD_SET = new Set<string>(CONTACT_MUTABLE_FIELDS);

// ---------- TR phone normalizer (digits-only) ----------

function normalizePhoneTr(raw: string): string | null {
  const digits = raw.replace(/\D/g, '');
  if (digits.length === 10) return `+90${digits}`;
  if (digits.length === 11 && digits.startsWith('0')) return `+90${digits.slice(1)}`;
  if (digits.length === 12 && digits.startsWith('90')) return `+${digits}`;
  return null;
}

// ---------- metadata sanitizer (changed_fields = names only) ----------

export function sanitizeContactMetadata(
  event: EventType,
  raw: Record<string, unknown> | null | undefined,
  ctx: Ctx,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!raw || typeof raw !== 'object') return out;

  if (event === 'contact.updated') {
    const arr = (raw as { changed_fields?: unknown }).changed_fields;
    if (Array.isArray(arr)) {
      const kept: string[] = [];
      let dropped = 0;
      for (const item of arr) {
        if (
          typeof item === 'string' &&
          CONTACT_FIELD_NAME.test(item) &&
          CONTACT_FIELD_SET.has(item)
        ) {
          kept.push(item);
        } else {
          dropped += 1;
        }
      }
      out.changed_fields = kept;
      if (dropped > 0) {
        logGate3Warn({
          fn: 'contact.update',
          event,
          note: `dropped_changed_fields=${dropped}`,
          correlationId: ctx.correlationId,
        });
      }
    } else {
      out.changed_fields = [];
    }
    return out;
  }

  if (event === 'contact.created') {
    const k = (raw as { kind?: unknown }).kind;
    if (k === 'person' || k === 'company') out.kind = k;
    return out;
  }

  if (event === 'contact.trashed') {
    const r = (raw as { reason?: unknown }).reason;
    if (typeof r === 'string' && /^[a-z_]{1,32}$/.test(r)) out.reason = r;
    return out;
  }

  return out;
}

// ---------- shared RPC dispatcher ----------

async function callRpc(
  fnName: string,
  rpc: string,
  args: Record<string, unknown>,
  ctx: Ctx,
): Promise<RpcDto> {
  // Strip undefined args (supabase-js serializes them to null otherwise).
  const cleaned: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(args)) {
    if (v !== undefined) cleaned[k] = v;
  }
  const { data, error } = await supabaseAdmin.rpc(rpc as never, cleaned as never);
  if (error) {
    const api = mapGate3Error(error);
    logGate3Error({
      fn: fnName,
      event: 'unknown',
      apiCode: api.code,
      gate3Code: api.gate3Code,
      correlationId: ctx.correlationId,
    });
    throw api;
  }
  if (!data || typeof data !== 'object') {
    const api = new Gate3ApiError(500, 'INTERNAL');
    logGate3Error({ fn: fnName, event: 'unknown', apiCode: api.code, correlationId: ctx.correlationId });
    throw api;
  }
  return data as RpcDto;
}

async function recordSafe(
  fnName: string,
  dto: RpcDto,
  event: EventType,
  subjectType: 'contact' | 'customer',
  ctx: Ctx,
  sanitize: (e: EventType, m: Record<string, unknown> | null | undefined, c: Ctx) => Record<string, unknown>,
): Promise<void> {
  try {
    const metadata = sanitize(event, dto.metadata, ctx);
    await recordEventBestEffort({
      event_type: event,
      workspace_id: dto.workspace_id ?? null,
      actor_user_id: ctx.userId,
      subject_type: subjectType,
      subject_id: dto.row_id,
      metadata,
    });
  } catch {
    // Already best-effort inside recordEventBestEffort; defensive catch only.
    logGate3Warn({ fn: fnName, event, note: 'event_record_threw', correlationId: ctx.correlationId });
  }
}

// ---------- handlers ----------

export async function handleContactCreate(
  data: ContactCreateInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const payload: Record<string, unknown> = { kind: data.kind };
  if (data.first_name) payload.first_name = data.first_name;
  if (data.last_name) payload.last_name = data.last_name;
  if (data.company_name) payload.company_name = data.company_name;
  if (data.primary_email) payload.primary_email = data.primary_email;
  if (data.primary_phone_raw) {
    payload.primary_phone_raw = data.primary_phone_raw;
    const e164 = normalizePhoneTr(data.primary_phone_raw);
    if (e164) payload.primary_phone_e164 = e164;
  }
  const dto = await callRpc(
    'contact.create',
    'server_gate3_contact_create',
    {
      _actor_user_id: ctx.userId,
      _workspace_id: data.workspace_id,
      _payload: payload,
    },
    ctx,
  );
  await recordSafe('contact.create', dto, 'contact.created', 'contact', ctx, sanitizeContactMetadata);
  return { row_id: dto.row_id };
}

export async function handleContactUpdate(
  data: ContactUpdateInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const payload: Record<string, unknown> = {};
  if (data.workspace_id !== undefined) payload.workspace_id = data.workspace_id; // RPC rejects mismatch
  if (data.kind !== undefined) payload.kind = data.kind;
  if (data.first_name !== undefined) payload.first_name = data.first_name;
  if (data.last_name !== undefined) payload.last_name = data.last_name;
  if (data.company_name !== undefined) payload.company_name = data.company_name;
  if (data.primary_email !== undefined) payload.primary_email = data.primary_email;
  if (data.primary_phone_raw !== undefined) {
    payload.primary_phone_raw = data.primary_phone_raw;
    if (data.primary_phone_raw) {
      const e164 = normalizePhoneTr(data.primary_phone_raw);
      payload.primary_phone_e164 = e164;
    } else {
      payload.primary_phone_e164 = null;
    }
  }
  const dto = await callRpc(
    'contact.update',
    'server_gate3_contact_update',
    {
      _actor_user_id: ctx.userId,
      _contact_id: data.contact_id,
      _payload: payload,
    },
    ctx,
  );
  await recordSafe('contact.update', dto, 'contact.updated', 'contact', ctx, sanitizeContactMetadata);
  return { row_id: dto.row_id };
}

export async function handleContactTrash(
  data: ContactTrashInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const dto = await callRpc(
    'contact.trash',
    'server_gate3_contact_trash',
    {
      _actor_user_id: ctx.userId,
      _contact_id: data.contact_id,
      _reason: data.reason,
    },
    ctx,
  );
  await recordSafe('contact.trash', dto, 'contact.trashed', 'contact', ctx, sanitizeContactMetadata);
  return { row_id: dto.row_id };
}

export async function handleContactRestore(
  data: ContactRestoreInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const dto = await callRpc(
    'contact.restore',
    'server_gate3_contact_restore',
    {
      _actor_user_id: ctx.userId,
      _contact_id: data.contact_id,
    },
    ctx,
  );
  await recordSafe('contact.restore', dto, 'contact.restored', 'contact', ctx, sanitizeContactMetadata);
  return { row_id: dto.row_id };
}

// Re-export for tests
export const __test__ = { normalizePhoneTr, UUID_RE };

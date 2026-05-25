// Gate 4B — Properties / Mülk server-only handlers.
//
// SERVER-ONLY. Imports the service-role client. Never reachable from
// client bundles (filename suffix .server.ts is blocked by Vite import
// protection).
//
// Invariants (asserted by tests/gate4b-static.test.ts):
//   - Each handler performs EXACTLY ONE supabaseAdmin.rpc('server_gate4b_*', ...) call.
//   - No supabaseAdmin.from('properties').<insert|update|delete|upsert>(...).
//   - _actor_user_id always equals userId from requireSupabaseAuth context.
//   - Only logGate4bError / logGate4bWarn for logging. No raw console.*.
//   - recordEventBestEffort is called AFTER the RPC succeeds, ONLY when
//     dto.metadata.no_op !== true, and ONLY with allow-listed metadata
//     derived from the DTO via sanitizeGate4bMetadata.

import { supabaseAdmin } from '@/integrations/supabase/client.server';
import { recordEventBestEffort, type EventType } from './app-events.server';
import { mapGate4bRpcError, Gate4bApiError } from './gate4b-errors.server';
import { logGate4bError, logGate4bWarn } from './gate4b-log.server';
import {
  PROPERTY_MUTABLE_FIELDS,
  Visibility,
  TrashReason,
  PropertyStatusSlug,
  type PropertyCreateInput,
  type PropertyUpdateInput,
  type PropertySetStatusInput,
  type PropertySetVisibilityInput,
  type PropertyTrashInput,
  type PropertyRestoreInput,
  type PropertyDefaultListInput,
} from './properties.schemas';

// ---------- shared types ----------

type RpcDto = {
  ok?: boolean;
  property_id?: string;
  workspace_id?: string;
  event_type?: string;
  subject_type?: string;
  subject_id?: string;
  metadata?: Record<string, unknown> | null;
  rows?: unknown;
  items?: unknown;
  next_offset?: number | null;
};

type Ctx = { userId: string; correlationId?: string };

/** Compact, PII-safe DTO returned to UI callers for mutations. */
export type PropertyMutationResult = {
  ok: true;
  property_id: string;
  workspace_id: string;
};

// ---------- metadata sanitizer (allow-list + value validation) ----------

const FIELD_NAME = /^[a-z_][a-z0-9_]{0,63}$/;
const REASON_TOKEN = /^[a-z_]{1,32}$/;
const FIELD_SET = new Set<string>(PROPERTY_MUTABLE_FIELDS);
const VIS_SET = new Set<string>(Visibility.options);
const STATUS_SET = new Set<string>(PropertyStatusSlug.options);
const REASON_SET = new Set<string>(TrashReason.options);

type Gate4bEvent = Extract<EventType, `property.${string}`>;

/**
 * Per-event-type allow-list filter. Drops any key not in the contract
 * §4 allow-list, drops sentinels (`no_op`, `slug_redacted`), and drops
 * values that fail per-key shape checks.
 *
 * Exported for unit testing.
 */
export function sanitizeGate4bMetadata(
  event: Gate4bEvent,
  raw: Record<string, unknown> | null | undefined,
  ctx: Ctx,
  fnName = 'property',
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!raw || typeof raw !== 'object') return out;

  if (event === 'property.updated') {
    const arr = (raw as { changed_fields?: unknown }).changed_fields;
    if (Array.isArray(arr)) {
      const kept: string[] = [];
      let dropped = 0;
      for (const item of arr) {
        if (typeof item === 'string' && FIELD_NAME.test(item) && FIELD_SET.has(item)) {
          kept.push(item);
        } else {
          dropped += 1;
        }
      }
      out.changed_fields = kept;
      if (dropped > 0) {
        logGate4bWarn({
          fn: fnName,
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

  if (event === 'property.visibility_changed') {
    const from = (raw as { from?: unknown }).from;
    const to = (raw as { to?: unknown }).to;
    if (typeof from === 'string' && VIS_SET.has(from)) out.from = from;
    if (typeof to === 'string' && VIS_SET.has(to)) out.to = to;
    return out;
  }

  if (event === 'property.status_changed') {
    const fromSlug = (raw as { from_slug?: unknown }).from_slug;
    const toSlug = (raw as { to_slug?: unknown }).to_slug;
    if (typeof fromSlug === 'string' && STATUS_SET.has(fromSlug)) out.from_slug = fromSlug;
    if (typeof toSlug === 'string' && STATUS_SET.has(toSlug)) out.to_slug = toSlug;
    return out;
  }

  if (event === 'property.trashed') {
    const r = (raw as { reason?: unknown }).reason;
    if (typeof r === 'string' && REASON_TOKEN.test(r) && REASON_SET.has(r)) out.reason = r;
    return out;
  }

  // created / restored: no metadata keys.
  return out;
}

// ---------- RPC plumbing ----------

function isNoOp(dto: RpcDto | null | undefined): boolean {
  const m = dto?.metadata;
  return !!m && typeof m === 'object' && (m as { no_op?: unknown }).no_op === true;
}

function stripUndefined(obj: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(obj)) {
    if (v !== undefined) out[k] = v;
  }
  return out;
}

async function callRpc(
  fnName: string,
  rpc: string,
  args: Record<string, unknown>,
  ctx: Ctx,
): Promise<RpcDto> {
  const cleaned = stripUndefined(args);
  const { data, error } = await supabaseAdmin.rpc(rpc as never, cleaned as never);
  if (error) {
    const api = mapGate4bRpcError(error);
    logGate4bError({
      fn: fnName,
      event: 'unknown',
      apiCode: api.code,
      gate4bCode: api.gate4bCode,
      correlationId: ctx.correlationId,
    });
    throw api;
  }
  if (!data || typeof data !== 'object') {
    const api = new Gate4bApiError(500, 'gate4b.internal_error');
    logGate4bError({
      fn: fnName,
      event: 'unknown',
      apiCode: api.code,
      correlationId: ctx.correlationId,
    });
    throw api;
  }
  return data as RpcDto;
}

async function recordSafe(
  fnName: string,
  dto: RpcDto,
  event: Gate4bEvent,
  ctx: Ctx,
): Promise<void> {
  if (isNoOp(dto)) return;
  try {
    const metadata = sanitizeGate4bMetadata(event, dto.metadata ?? null, ctx, fnName);
    await recordEventBestEffort({
      event_type: event,
      workspace_id: dto.workspace_id ?? null,
      actor_user_id: ctx.userId,
      subject_type: 'property',
      subject_id: dto.property_id ?? null,
      metadata,
    });
  } catch {
    logGate4bWarn({
      fn: fnName,
      event,
      note: 'event_record_threw',
      correlationId: ctx.correlationId,
    });
  }
}

function toResult(dto: RpcDto): PropertyMutationResult {
  if (!dto.property_id || !dto.workspace_id) {
    throw new Gate4bApiError(500, 'gate4b.internal_error');
  }
  return {
    ok: true,
    property_id: dto.property_id,
    workspace_id: dto.workspace_id,
  };
}

// ---------- handlers ----------

export async function handleCreateProperty(
  data: PropertyCreateInput,
  ctx: Ctx,
): Promise<PropertyMutationResult> {
  const dto = await callRpc(
    'property.create',
    'server_gate4b_property_create',
    {
      _actor_user_id: ctx.userId,
      _workspace_id: data.workspace_id,
      _title: data.title,
      _op_type: data.op_type,
      _currency_code: data.currency_code,
      _status_slug: data.status_slug,
      _owner_contact_id: data.owner_contact_id,
      _property_type_term_id: data.property_type_term_id,
      _room_count_term_id: data.room_count_term_id,
      _building_age_term_id: data.building_age_term_id,
      _price: data.price,
      _area_id: data.area_id,
      _address_text: data.address_text,
      _gross_sqm: data.gross_sqm,
      _net_sqm: data.net_sqm,
      _floor: data.floor,
      _floor_label: data.floor_label,
      _total_floors: data.total_floors,
      _visibility: data.visibility,
    },
    ctx,
  );
  await recordSafe('property.create', dto, 'property.created', ctx);
  return toResult(dto);
}

export async function handleUpdateProperty(
  data: PropertyUpdateInput,
  ctx: Ctx,
): Promise<PropertyMutationResult> {
  const dto = await callRpc(
    'property.update',
    'server_gate4b_property_update',
    {
      _actor_user_id: ctx.userId,
      _property_id: data.property_id,
      _title: data.title,
      _op_type: data.op_type,
      _currency_code: data.currency_code,
      _price: data.price,
      _property_type_term_id: data.property_type_term_id,
      _room_count_term_id: data.room_count_term_id,
      _building_age_term_id: data.building_age_term_id,
      _area_id: data.area_id,
      _address_text: data.address_text,
      _gross_sqm: data.gross_sqm,
      _net_sqm: data.net_sqm,
      _floor: data.floor,
      _floor_label: data.floor_label,
      _total_floors: data.total_floors,
      _owner_contact_id: data.owner_contact_id,
      _clear_fields: data.clear_fields,
    },
    ctx,
  );
  await recordSafe('property.update', dto, 'property.updated', ctx);
  return toResult(dto);
}

export async function handleSetPropertyStatus(
  data: PropertySetStatusInput,
  ctx: Ctx,
): Promise<PropertyMutationResult> {
  const dto = await callRpc(
    'property.setStatus',
    'server_gate4b_property_set_status',
    {
      _actor_user_id: ctx.userId,
      _property_id: data.property_id,
      _status_slug: data.status_slug,
    },
    ctx,
  );
  await recordSafe('property.setStatus', dto, 'property.status_changed', ctx);
  return toResult(dto);
}

export async function handleSetPropertyVisibility(
  data: PropertySetVisibilityInput,
  ctx: Ctx,
): Promise<PropertyMutationResult> {
  const dto = await callRpc(
    'property.setVisibility',
    'server_gate4b_property_set_visibility',
    {
      _actor_user_id: ctx.userId,
      _property_id: data.property_id,
      _visibility: data.visibility,
    },
    ctx,
  );
  await recordSafe('property.setVisibility', dto, 'property.visibility_changed', ctx);
  return toResult(dto);
}

export async function handleTrashProperty(
  data: PropertyTrashInput,
  ctx: Ctx,
): Promise<PropertyMutationResult> {
  const dto = await callRpc(
    'property.trash',
    'server_gate4b_property_trash',
    {
      _actor_user_id: ctx.userId,
      _property_id: data.property_id,
      _reason: data.reason,
    },
    ctx,
  );
  await recordSafe('property.trash', dto, 'property.trashed', ctx);
  return toResult(dto);
}

export async function handleRestoreProperty(
  data: PropertyRestoreInput,
  ctx: Ctx,
): Promise<PropertyMutationResult> {
  const dto = await callRpc(
    'property.restore',
    'server_gate4b_property_restore',
    {
      _actor_user_id: ctx.userId,
      _property_id: data.property_id,
    },
    ctx,
  );
  await recordSafe('property.restore', dto, 'property.restored', ctx);
  return toResult(dto);
}

// ---------- read: default list (no app_event emitted) ----------

type JsonValue =
  | string
  | number
  | boolean
  | null
  | { [k: string]: JsonValue }
  | JsonValue[];

export type PropertyListResult = { ok: true; rows: JsonValue[] };

export async function handleListDefaultProperties(
  data: PropertyDefaultListInput,
  ctx: Ctx,
): Promise<PropertyListResult> {
  const dto = await callRpc(
    'property.defaultList',
    'server_gate4b_property_default_list',
    {
      _actor_user_id: ctx.userId,
      _workspace_id: data.workspace_id,
      _limit: data.limit,
      _offset: data.offset,
    },
    ctx,
  );
  // RPC returns `items`; tolerate legacy `rows` for forward-compat.
  const raw = Array.isArray(dto.items)
    ? (dto.items as JsonValue[])
    : Array.isArray(dto.rows)
      ? (dto.rows as JsonValue[])
      : [];
  // No recordEventBestEffort call — default_list never emits an app_event.
  return { ok: true, rows: raw };
}

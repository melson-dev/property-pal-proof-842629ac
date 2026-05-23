// Gate 4A — Customer Requests / Talep server-only handlers.
//
// SERVER-ONLY. Imports the service-role client. Never reachable from client
// bundles (filename suffix .server.ts is blocked by Vite import protection).
//
// Invariants (asserted by tests/gate4a-static.test.ts):
//   - Each handler performs EXACTLY ONE supabaseAdmin.rpc('server_gate4a_*', ...) call.
//   - No supabaseAdmin.from('customer_requests'|'customer_request_*').<insert|update|delete|upsert>(...).
//   - _actor_user_id always equals userId from requireSupabaseAuth context.
//   - Only logGate4aError / logGate4aWarn for logging. No raw console.*.
//   - recordEventBestEffort is called AFTER the RPC succeeds, ONLY when
//     dto.metadata.no_op !== true, and ONLY with allow-listed metadata
//     derived from the DTO via sanitizeGate4aMetadata.

import { supabaseAdmin } from '@/integrations/supabase/client.server';
import { recordEventBestEffort, type EventType } from './app-events.server';
import { mapGate4aRpcError, Gate4aApiError } from './gate4a-errors.server';
import { logGate4aError, logGate4aWarn } from './gate4a-log.server';
import {
  CUSTOMER_REQUEST_MUTABLE_FIELDS,
  Visibility,
  TrashReason,
  StatusSlug,
  type CustomerRequestCreateInput,
  type CustomerRequestUpdateInput,
  type CustomerRequestSetStatusInput,
  type CustomerRequestSetVisibilityInput,
  type CustomerRequestTrashInput,
  type CustomerRequestRestoreInput,
  type CustomerRequestSetAreasInput,
  type CustomerRequestSetFeaturesInput,
  type CustomerRequestSetVocabInput,
  type CustomerRequestDefaultListInput,
} from './customer-requests.schemas';

// ---------- shared types ----------

type RpcDto = {
  ok?: boolean;
  request_id?: string;
  workspace_id?: string;
  customer_id?: string;
  event_type?: string;
  subject_type?: string;
  subject_id?: string;
  metadata?: Record<string, unknown> | null;
  rows?: unknown;
};

type Ctx = { userId: string; correlationId?: string };

/** Compact, PII-safe DTO returned to UI callers for mutations. */
export type MutationResult = {
  ok: true;
  request_id: string;
  workspace_id: string;
  customer_id: string;
};

// ---------- metadata sanitizer (allow-list + value validation) ----------

const FIELD_NAME = /^[a-z_][a-z0-9_]{0,63}$/;
const REASON_TOKEN = /^[a-z_]{1,32}$/;
const FIELD_SET = new Set<string>(CUSTOMER_REQUEST_MUTABLE_FIELDS);
const VIS_SET = new Set<string>(Visibility.options);
const STATUS_SET = new Set<string>(StatusSlug.options);
const REASON_SET = new Set<string>(TrashReason.options);
const VOCAB_CAT_SET = new Set<string>([
  'purposes',
  'property_types',
  'room_counts',
  'floor_prefs',
  'building_age_prefs',
]);

type Gate4aEvent = Extract<EventType, `customer_request.${string}`>;

const NON_NEG_INT = (v: unknown): v is number =>
  typeof v === 'number' && Number.isInteger(v) && v >= 0;

/**
 * Per-event-type allow-list filter. Drops any key not in 0059 § Metadata
 * allow-list, drops any sentinel (`no_op`, `slug_redacted`), and drops
 * values that fail per-key shape checks.
 *
 * Exported for unit testing.
 */
export function sanitizeGate4aMetadata(
  event: Gate4aEvent,
  raw: Record<string, unknown> | null | undefined,
  ctx: Ctx,
  fnName = 'customer_request',
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!raw || typeof raw !== 'object') return out;

  if (event === 'customer_request.updated') {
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
        logGate4aWarn({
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

  if (event === 'customer_request.visibility_changed') {
    const from = (raw as { from?: unknown }).from;
    const to = (raw as { to?: unknown }).to;
    if (typeof from === 'string' && VIS_SET.has(from)) out.from = from;
    if (typeof to === 'string' && VIS_SET.has(to)) out.to = to;
    return out;
  }

  if (event === 'customer_request.status_changed') {
    // Approved slugs ONLY. Reject objects, sentinel strings, anything else.
    const fromSlug = (raw as { from_slug?: unknown }).from_slug;
    const toSlug = (raw as { to_slug?: unknown }).to_slug;
    if (typeof fromSlug === 'string' && STATUS_SET.has(fromSlug)) out.from_slug = fromSlug;
    if (typeof toSlug === 'string' && STATUS_SET.has(toSlug)) out.to_slug = toSlug;
    return out;
  }

  if (event === 'customer_request.trashed') {
    const r = (raw as { reason?: unknown }).reason;
    if (typeof r === 'string' && REASON_TOKEN.test(r) && REASON_SET.has(r)) out.reason = r;
    return out;
  }

  if (event === 'customer_request.areas_set') {
    const p = (raw as { preferred_count?: unknown }).preferred_count;
    const x = (raw as { excluded_count?: unknown }).excluded_count;
    if (NON_NEG_INT(p)) out.preferred_count = p;
    if (NON_NEG_INT(x)) out.excluded_count = x;
    return out;
  }

  if (event === 'customer_request.features_set') {
    const r = (raw as { required_count?: unknown }).required_count;
    const x = (raw as { excluded_count?: unknown }).excluded_count;
    if (NON_NEG_INT(r)) out.required_count = r;
    if (NON_NEG_INT(x)) out.excluded_count = x;
    return out;
  }

  if (event === 'customer_request.vocab_set') {
    const c = (raw as { category?: unknown }).category;
    const n = (raw as { count?: unknown }).count;
    if (typeof c === 'string' && VOCAB_CAT_SET.has(c)) out.category = c;
    if (NON_NEG_INT(n)) out.count = n;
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
    const api = mapGate4aRpcError(error);
    logGate4aError({
      fn: fnName,
      event: 'unknown',
      apiCode: api.code,
      gate4aCode: api.gate4aCode,
      correlationId: ctx.correlationId,
    });
    throw api;
  }
  if (!data || typeof data !== 'object') {
    const api = new Gate4aApiError(500, 'gate4a.internal_error');
    logGate4aError({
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
  event: Gate4aEvent,
  ctx: Ctx,
): Promise<void> {
  if (isNoOp(dto)) return;
  try {
    const metadata = sanitizeGate4aMetadata(event, dto.metadata ?? null, ctx, fnName);
    await recordEventBestEffort({
      event_type: event,
      workspace_id: dto.workspace_id ?? null,
      actor_user_id: ctx.userId,
      subject_type: 'customer_request',
      subject_id: dto.request_id ?? null,
      metadata,
    });
  } catch {
    logGate4aWarn({
      fn: fnName,
      event,
      note: 'event_record_threw',
      correlationId: ctx.correlationId,
    });
  }
}

function toResult(dto: RpcDto): MutationResult {
  if (!dto.request_id || !dto.workspace_id || !dto.customer_id) {
    throw new Gate4aApiError(500, 'gate4a.internal_error');
  }
  return {
    ok: true,
    request_id: dto.request_id,
    workspace_id: dto.workspace_id,
    customer_id: dto.customer_id,
  };
}

// ---------- handlers ----------

export async function handleCreateCustomerRequest(
  data: CustomerRequestCreateInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.create',
    'server_gate4a_request_create',
    {
      _actor_user_id: ctx.userId,
      _customer_id: data.customer_id,
      _op_type: data.op_type,
      _currency_code: data.currency_code,
      _visibility: data.visibility,
      _budget_min: data.budget_min,
      _budget_max: data.budget_max,
      _min_gross_sqm: data.min_gross_sqm,
      _max_gross_sqm: data.max_gross_sqm,
      _status_slug: data.status_slug,
    },
    ctx,
  );
  await recordSafe('customer_request.create', dto, 'customer_request.created', ctx);
  return toResult(dto);
}

export async function handleUpdateCustomerRequest(
  data: CustomerRequestUpdateInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.update',
    'server_gate4a_request_update',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _op_type: data.op_type,
      _currency_code: data.currency_code,
      _budget_min: data.budget_min,
      _budget_max: data.budget_max,
      _min_gross_sqm: data.min_gross_sqm,
      _max_gross_sqm: data.max_gross_sqm,
      _clear_fields: data.clear_fields,
    },
    ctx,
  );
  await recordSafe('customer_request.update', dto, 'customer_request.updated', ctx);
  return toResult(dto);
}

export async function handleSetCustomerRequestStatus(
  data: CustomerRequestSetStatusInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.setStatus',
    'server_gate4a_request_set_status',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _status_slug: data.status_slug,
    },
    ctx,
  );
  await recordSafe('customer_request.setStatus', dto, 'customer_request.status_changed', ctx);
  return toResult(dto);
}

export async function handleSetCustomerRequestVisibility(
  data: CustomerRequestSetVisibilityInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.setVisibility',
    'server_gate4a_request_set_visibility',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _visibility: data.visibility,
    },
    ctx,
  );
  await recordSafe(
    'customer_request.setVisibility',
    dto,
    'customer_request.visibility_changed',
    ctx,
  );
  return toResult(dto);
}

export async function handleTrashCustomerRequest(
  data: CustomerRequestTrashInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.trash',
    'server_gate4a_request_trash',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _reason: data.reason,
    },
    ctx,
  );
  await recordSafe('customer_request.trash', dto, 'customer_request.trashed', ctx);
  return toResult(dto);
}

export async function handleRestoreCustomerRequest(
  data: CustomerRequestRestoreInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.restore',
    'server_gate4a_request_restore',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
    },
    ctx,
  );
  await recordSafe('customer_request.restore', dto, 'customer_request.restored', ctx);
  return toResult(dto);
}

export async function handleSetCustomerRequestAreas(
  data: CustomerRequestSetAreasInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.setAreas',
    'server_gate4a_request_set_areas',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _preferred: data.preferred ?? [],
      _excluded: (data.excluded ?? []).map((area_id) => ({ area_id })),
    },
    ctx,
  );
  await recordSafe('customer_request.setAreas', dto, 'customer_request.areas_set', ctx);
  return toResult(dto);
}

export async function handleSetCustomerRequestFeatures(
  data: CustomerRequestSetFeaturesInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    'customer_request.setFeatures',
    'server_gate4a_request_set_features',
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _required: (data.required ?? []).map((feature_tag_id) => ({ feature_tag_id })),
      _excluded: (data.excluded ?? []).map((feature_tag_id) => ({ feature_tag_id })),
    },
    ctx,
  );
  await recordSafe('customer_request.setFeatures', dto, 'customer_request.features_set', ctx);
  return toResult(dto);
}

async function handleVocab(
  fnName: string,
  rpc: string,
  data: CustomerRequestSetVocabInput,
  ctx: Ctx,
): Promise<MutationResult> {
  const dto = await callRpc(
    fnName,
    rpc,
    {
      _actor_user_id: ctx.userId,
      _request_id: data.request_id,
      _term_ids: data.term_ids.map((term_id) => ({ term_id })),
    },
    ctx,
  );
  await recordSafe(fnName, dto, 'customer_request.vocab_set', ctx);
  return toResult(dto);
}

export function handleSetCustomerRequestVocabPurposes(
  data: CustomerRequestSetVocabInput,
  ctx: Ctx,
): Promise<MutationResult> {
  return handleVocab(
    'customer_request.setVocabPurposes',
    'server_gate4a_request_set_vocab_purposes',
    data,
    ctx,
  );
}

export function handleSetCustomerRequestVocabPropertyTypes(
  data: CustomerRequestSetVocabInput,
  ctx: Ctx,
): Promise<MutationResult> {
  return handleVocab(
    'customer_request.setVocabPropertyTypes',
    'server_gate4a_request_set_vocab_property_types',
    data,
    ctx,
  );
}

export function handleSetCustomerRequestVocabRoomCounts(
  data: CustomerRequestSetVocabInput,
  ctx: Ctx,
): Promise<MutationResult> {
  return handleVocab(
    'customer_request.setVocabRoomCounts',
    'server_gate4a_request_set_vocab_room_counts',
    data,
    ctx,
  );
}

export function handleSetCustomerRequestVocabFloorPrefs(
  data: CustomerRequestSetVocabInput,
  ctx: Ctx,
): Promise<MutationResult> {
  return handleVocab(
    'customer_request.setVocabFloorPrefs',
    'server_gate4a_request_set_vocab_floor_prefs',
    data,
    ctx,
  );
}

export function handleSetCustomerRequestVocabBuildingAgePrefs(
  data: CustomerRequestSetVocabInput,
  ctx: Ctx,
): Promise<MutationResult> {
  return handleVocab(
    'customer_request.setVocabBuildingAgePrefs',
    'server_gate4a_request_set_vocab_building_age_prefs',
    data,
    ctx,
  );
}

// ---------- read: default list (no app_event emitted) ----------

type JsonValue =
  | string
  | number
  | boolean
  | null
  | { [k: string]: JsonValue }
  | JsonValue[];

export type CustomerRequestListResult = { ok: true; rows: JsonValue[] };

export async function handleListDefaultCustomerRequests(
  data: CustomerRequestDefaultListInput,
  ctx: Ctx,
): Promise<CustomerRequestListResult> {
  const dto = await callRpc(
    'customer_request.defaultList',
    'server_gate4a_request_default_list',
    {
      _actor_user_id: ctx.userId,
      _workspace_id: data.workspace_id,
      _limit: data.limit,
      _offset: data.offset,
    },
    ctx,
  );
  const rows = Array.isArray(dto.rows) ? (dto.rows as JsonValue[]) : [];
  // No recordEventBestEffort call — default_list never emits an app_event.
  return { ok: true, rows };
}


// Gate 4B — typed RPC error mapper. SERVER-ONLY.
//
// PII-safe by construction:
//   - Extracts only the leading `gate4b.<token>` substring from a raw PG
//     error message. Discards SQLSTATE, constraint names, detail/hint,
//     and any user-supplied values echoed by PostgreSQL.
//   - Unknown / unparseable errors collapse to `gate4b.internal_error` 500.
//
// `KNOWN` is the single source of truth for which gate4b codes the server
// may ever return; `gate4b-ui-errors.ts` mirrors this set and a static
// test asserts set-equality.

export type Gate4bApiErrorJSON = { code: string };

export class Gate4bApiError extends Error {
  readonly httpStatus: number;
  readonly code: string;        // public, namespaced (e.g. "gate4b.not_owner")
  readonly gate4bCode?: string; // internal log token (same value here)

  constructor(httpStatus: number, code: string, gate4bCode?: string) {
    super(code);
    this.httpStatus = httpStatus;
    this.code = code;
    this.gate4bCode = gate4bCode;
    this.name = 'Gate4bApiError';
  }

  toResponseJSON(): Gate4bApiErrorJSON {
    return { code: this.code };
  }
}

// ---------- gate4b.<token> extractor (PII-safe) ----------

const GATE4B_TOKEN_RE = /\bgate4b\.([a-z_][a-z0-9_]*)/;

export function extractGate4bCode(err: unknown): string | undefined {
  const raw = (err as { message?: unknown })?.message;
  if (typeof raw !== 'string') return undefined;
  const m = raw.match(GATE4B_TOKEN_RE);
  return m ? m[1] : undefined;
}

// ---------- canonical catalog (mirrors 0079 § Error mapping) ----------

const MAP: Record<string, { status: number }> = {
  // Authorization (403)
  not_workspace_member:          { status: 403 },
  not_owner:                     { status: 403 },

  // Required inputs (400)
  workspace_required:            { status: 400 },
  property_required:             { status: 400 },
  title_required:                { status: 400 },
  op_type_required:              { status: 400 },
  currency_required:             { status: 400 },
  visibility_required:           { status: 400 },
  trash_reason_required:         { status: 400 },

  // Not-found (404)
  property_not_found:            { status: 404 },
  owner_contact_not_found:       { status: 404 },
  area_unknown:                  { status: 404 },

  // State conflicts (409)
  property_in_trash:             { status: 409 },
  property_already_trashed:      { status: 409 },
  property_not_trashed:          { status: 409 },
  owner_contact_wrong_workspace: { status: 409 },
  owner_contact_trashed:         { status: 409 },
  area_inactive:                 { status: 409 },

  // Validation (400)
  title_too_long:                { status: 400 },
  status_unknown:                { status: 400 },
  price_negative:                { status: 400 },
  gross_sqm_negative:            { status: 400 },
  net_sqm_negative:              { status: 400 },
  net_gt_gross:                  { status: 400 },
  total_floors_negative:         { status: 400 },
  floor_gt_total:                { status: 400 },
  floor_label_too_long:          { status: 400 },
  update_field_invalid:          { status: 400 },

  // Operator / infrastructure (500)
  status_default_missing:        { status: 500 },
  helper_signature_drift:        { status: 500 },
  helper_missing:                { status: 500 },
  table_missing:                 { status: 500 },

  // Fallback (500)
  internal_error:                { status: 500 },
};

/** Public, namespaced codes the server may ever return. Mirrored by UI. */
export const KNOWN: ReadonlySet<string> = new Set(
  Object.keys(MAP).map((token) => `gate4b.${token}`),
);

export function mapGate4bRpcError(err: unknown): Gate4bApiError {
  const token = extractGate4bCode(err);
  if (!token || !MAP[token]) {
    return new Gate4bApiError(500, 'gate4b.internal_error');
  }
  return new Gate4bApiError(MAP[token].status, `gate4b.${token}`, token);
}

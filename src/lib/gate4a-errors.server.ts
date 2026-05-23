// Gate 4A — typed RPC error mapper. SERVER-ONLY.
//
// PII-safe by construction:
//   - Only extracts the leading `gate4a.<token>` substring from a raw PG
//     error message. Discards everything else (constraint names, SQLSTATE,
//     PostgreSQL detail/hint/where, user-supplied values that may have been
//     echoed by the DB error formatter).
//   - Unknown / unparseable errors collapse to `gate4a.internal_error` 500.
//     No httpStatus leakage, no original message.
//
// The exported `KNOWN` set is the single source of truth for which gate4a
// codes the server may ever return. `gate4a-ui-errors.ts` mirrors this set
// and a unit test asserts set-equality between the two.

export type Gate4aApiErrorJSON = { code: string };

export class Gate4aApiError extends Error {
  readonly httpStatus: number;
  readonly code: string;        // public, namespaced (e.g. "gate4a.not_owner")
  readonly gate4aCode?: string; // internal log token (same value here, never echoed)

  constructor(httpStatus: number, code: string, gate4aCode?: string) {
    super(code);
    this.httpStatus = httpStatus;
    this.code = code;
    this.gate4aCode = gate4aCode;
    this.name = 'Gate4aApiError';
  }

  toResponseJSON(): Gate4aApiErrorJSON {
    return { code: this.code };
  }
}

// ---------- gate4a.<token> extractor (PII-safe) ----------

const GATE4A_TOKEN_RE = /\bgate4a\.([a-z_][a-z0-9_]*)/;

export function extractGate4aCode(err: unknown): string | undefined {
  const raw = (err as { message?: unknown })?.message;
  if (typeof raw !== 'string') return undefined;
  const m = raw.match(GATE4A_TOKEN_RE);
  return m ? m[1] : undefined;
}

// ---------- canonical catalog (mirrors 0059 § Typed error catalog) ----------

const MAP: Record<string, { status: number }> = {
  // Authorization (403)
  not_workspace_member:     { status: 403 },
  not_owner:                { status: 403 },

  // Required inputs (400)
  customer_required:        { status: 400 },
  request_required:         { status: 400 },
  workspace_required:       { status: 400 },
  visibility_required:      { status: 400 },
  trash_reason_required:    { status: 400 },

  // Not-found (404)
  customer_not_found:       { status: 404 },
  request_not_found:        { status: 404 },

  // State conflicts (409)
  customer_trashed:         { status: 409 },
  request_in_trash:         { status: 409 },
  request_already_trashed:  { status: 409 },
  request_not_trashed:      { status: 409 },
  areas_overlap:            { status: 409 },
  features_overlap:         { status: 409 },

  // Validation (400)
  budget_range_invalid:     { status: 400 },
  sqm_range_invalid:        { status: 400 },
  update_field_invalid:     { status: 400 },
  status_invalid_slug:      { status: 400 },
  status_deprecated:        { status: 400 },
  areas_cap_exceeded:       { status: 400 },
  area_weight_out_of_range: { status: 400 },
  area_deleted:             { status: 400 },
  features_cap_exceeded:    { status: 400 },
  feature_deprecated:       { status: 400 },
  vocab_wrong_category:     { status: 400 },
  vocab_cap_exceeded:       { status: 400 },

  // Fallback (500)
  internal_error:           { status: 500 },
};

/** Public, namespaced codes the server may ever return. Mirrored by UI. */
export const KNOWN: ReadonlySet<string> = new Set(
  Object.keys(MAP).map((token) => `gate4a.${token}`),
);

export function mapGate4aRpcError(err: unknown): Gate4aApiError {
  const token = extractGate4aCode(err);
  if (!token || !MAP[token]) {
    return new Gate4aApiError(500, 'gate4a.internal_error');
  }
  return new Gate4aApiError(MAP[token].status, `gate4a.${token}`, token);
}

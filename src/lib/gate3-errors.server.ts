// Gate 3D — typed error mapper. Server-only.
//
// PII-safe by construction:
//   - Only extracts the leading `gate3.<token>` substring from a raw error
//     message. Discards everything else (constraint names, SQLSTATE,
//     PostgreSQL detail/hint/where, user-supplied values that may have been
//     echoed by the DB error formatter).
//   - INTERNAL responses surface as exactly `{ code: "INTERNAL" }`. No
//     httpStatus leakage, no original message.

export type Gate3ApiErrorJSON = { code: string };

export class Gate3ApiError extends Error {
  readonly httpStatus: number;
  readonly code: string;
  // gate3Code is internal-only — surfaced to logs, NEVER to API response body.
  readonly gate3Code?: string;

  constructor(httpStatus: number, code: string, gate3Code?: string) {
    super(code);
    this.httpStatus = httpStatus;
    this.code = code;
    this.gate3Code = gate3Code;
    this.name = 'Gate3ApiError';
  }

  toResponseJSON(): Gate3ApiErrorJSON {
    return { code: this.code };
  }
}

// ---------- gate3.<token> extractor (PII-safe) ----------

const GATE3_TOKEN_RE = /^gate3\.([a-z_][a-z0-9_]*)/;

export function extractGate3Code(err: unknown): string | undefined {
  const raw = (err as { message?: unknown })?.message;
  if (typeof raw !== 'string') return undefined;
  const m = raw.match(GATE3_TOKEN_RE);
  return m ? m[1] : undefined;
}

// ---------- mapping table ----------

const MAP: Record<string, { status: number; code: string }> = {
  // Generic
  row_not_found: { status: 404, code: 'ROW_NOT_FOUND' },
  row_is_trashed: { status: 409, code: 'ROW_IS_TRASHED' },
  row_already_trashed: { status: 409, code: 'ROW_ALREADY_TRASHED' },
  row_not_trashed: { status: 409, code: 'ROW_NOT_TRASHED' },
  forbidden: { status: 403, code: 'FORBIDDEN' },
  workspace_id_mismatch: { status: 400, code: 'WORKSPACE_MISMATCH' },
  workspace_id_required: { status: 400, code: 'WORKSPACE_REQUIRED' },
  reason_required: { status: 400, code: 'REASON_REQUIRED' },
  // Contact-specific
  contact_not_found: { status: 404, code: 'CONTACT_NOT_FOUND' },
  contact_is_trashed: { status: 409, code: 'CONTACT_IS_TRASHED' },
  contact_workspace_mismatch: { status: 400, code: 'CONTACT_WORKSPACE_MISMATCH' },
  contact_has_active_customer: { status: 409, code: 'CONTACT_HAS_ACTIVE_CUSTOMER' },
  // Customer-specific
  active_customer_already_exists: { status: 409, code: 'DUPLICATE_ACTIVE_CUSTOMER' },
  assigned_to_not_member: { status: 400, code: 'ASSIGNEE_NOT_MEMBER' },
  account_owner_not_member: { status: 400, code: 'ACCOUNT_OWNER_NOT_MEMBER' },
  // Server-fn bugs / invariant violations → INTERNAL
  actor_field_required: { status: 500, code: 'INTERNAL' },
  active_row_invariant_violation: { status: 500, code: 'INTERNAL' },
  trashed_row_invariant_violation: { status: 500, code: 'INTERNAL' },
  rpc_signature_invariant: { status: 500, code: 'INTERNAL' },
  rpc_authz_invariant: { status: 500, code: 'INTERNAL' },
  display_name_unresolvable: { status: 400, code: 'DISPLAY_NAME_UNRESOLVABLE' },
};

export function mapGate3Error(err: unknown): Gate3ApiError {
  const gate3Code = extractGate3Code(err);
  if (!gate3Code) {
    return new Gate3ApiError(500, 'INTERNAL');
  }
  // Handle parameterized invalid_argument: <name> — collapse to INVALID_ARGUMENT.
  if (gate3Code === 'invalid_argument') {
    return new Gate3ApiError(400, 'INVALID_ARGUMENT', gate3Code);
  }
  const m = MAP[gate3Code];
  if (!m) return new Gate3ApiError(500, 'INTERNAL', gate3Code);
  return new Gate3ApiError(m.status, m.code, gate3Code);
}

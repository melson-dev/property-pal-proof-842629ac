// Gate 3D — gate3-errors mapper unit tests.
// Asserts PII-safe extraction and that unknown DB errors collapse to INTERNAL.
import { describe, it, expect } from 'vitest';
import { mapGate3Error, extractGate3Code, Gate3ApiError } from '../gate3-errors.server';

function pgErr(message: string, extra: Record<string, unknown> = {}) {
  return { message, code: '23505', details: 'Key (email)=(secret@example.com) already exists', hint: 'h', ...extra };
}

describe('extractGate3Code', () => {
  it('extracts the leading token only', () => {
    expect(extractGate3Code({ message: 'gate3.forbidden trailing junk' })).toBe('forbidden');
  });
  it('returns undefined for non-gate3 messages', () => {
    expect(extractGate3Code({ message: 'duplicate key value' })).toBeUndefined();
    expect(extractGate3Code({})).toBeUndefined();
    expect(extractGate3Code(null)).toBeUndefined();
  });
  it('does not include constraint name, details, or sqlstate', () => {
    const code = extractGate3Code(pgErr('gate3.active_customer_already_exists: blah blah'));
    expect(code).toBe('active_customer_already_exists');
  });
});

describe('mapGate3Error — typed cases', () => {
  const cases: Array<[string, number, string]> = [
    ['gate3.row_not_found', 404, 'ROW_NOT_FOUND'],
    ['gate3.row_is_trashed', 409, 'ROW_IS_TRASHED'],
    ['gate3.row_already_trashed', 409, 'ROW_ALREADY_TRASHED'],
    ['gate3.row_not_trashed', 409, 'ROW_NOT_TRASHED'],
    ['gate3.forbidden', 403, 'FORBIDDEN'],
    ['gate3.workspace_id_mismatch', 400, 'WORKSPACE_MISMATCH'],
    ['gate3.workspace_id_required', 400, 'WORKSPACE_REQUIRED'],
    ['gate3.reason_required', 400, 'REASON_REQUIRED'],
    ['gate3.contact_not_found', 404, 'CONTACT_NOT_FOUND'],
    ['gate3.contact_is_trashed', 409, 'CONTACT_IS_TRASHED'],
    ['gate3.contact_workspace_mismatch', 400, 'CONTACT_WORKSPACE_MISMATCH'],
    ['gate3.contact_has_active_customer', 409, 'CONTACT_HAS_ACTIVE_CUSTOMER'],
    ['gate3.active_customer_already_exists', 409, 'DUPLICATE_ACTIVE_CUSTOMER'],
    ['gate3.assigned_to_not_member', 400, 'ASSIGNEE_NOT_MEMBER'],
    ['gate3.account_owner_not_member', 400, 'ACCOUNT_OWNER_NOT_MEMBER'],
    ['gate3.actor_field_required', 500, 'INTERNAL'],
    ['gate3.active_row_invariant_violation', 500, 'INTERNAL'],
  ];
  for (const [msg, status, code] of cases) {
    it(`${msg} → ${status} ${code}`, () => {
      const e = mapGate3Error({ message: msg });
      expect(e.httpStatus).toBe(status);
      expect(e.code).toBe(code);
    });
  }
});

describe('mapGate3Error — unknown / PII leak prevention', () => {
  it('unknown gate3.* token → INTERNAL with gate3Code preserved for logs only', () => {
    const e = mapGate3Error({ message: 'gate3.unheard_of_thing oops' });
    expect(e.httpStatus).toBe(500);
    expect(e.code).toBe('INTERNAL');
    expect(e.gate3Code).toBe('unheard_of_thing');
    // Response body never includes gate3Code:
    expect(e.toResponseJSON()).toEqual({ code: 'INTERNAL' });
  });

  it('unknown DB error (no gate3 prefix) → 500 INTERNAL, response body has no leakage', () => {
    const e = mapGate3Error(pgErr('duplicate key value violates unique constraint "customers_ux_active"'));
    expect(e.httpStatus).toBe(500);
    expect(e.code).toBe('INTERNAL');
    const body = JSON.stringify(e.toResponseJSON());
    expect(body).toBe('{"code":"INTERNAL"}');
    expect(body).not.toContain('duplicate');
    expect(body).not.toContain('customers_ux_active');
    expect(body).not.toContain('secret@example.com');
    expect(body).not.toContain('23505');
  });

  it('returns a Gate3ApiError instance', () => {
    expect(mapGate3Error({ message: 'gate3.forbidden' })).toBeInstanceOf(Gate3ApiError);
  });
});

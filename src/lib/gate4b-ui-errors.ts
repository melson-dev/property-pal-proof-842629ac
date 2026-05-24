// Gate 4B — stable API error code -> user-facing message.
//
// Pure mapping. No PII, no SQLSTATE, no raw DB strings. Unknown codes fall
// back to gate4b.internal_error.
//
// The KNOWN set MUST equal the KNOWN set exported by
// gate4b-errors.server.ts. A static test (gate4b-ui-static.test.ts)
// asserts set-equality and fails if either drifts.
//
// English fallback. Turkish i18n keys live under `prop.error.*` in
// `src/lib/i18n/crm.ts` and are wired by the Gate 4B UI gate.

const MESSAGES: Record<string, string> = {
  'gate4b.not_workspace_member':          "You don't have access to this workspace.",
  'gate4b.not_owner':                     'You can only modify properties you own.',

  'gate4b.workspace_required':            'A workspace is required.',
  'gate4b.property_required':             'A property is required.',
  'gate4b.title_required':                'Title is required.',
  'gate4b.op_type_required':              'Please select sale or rent.',
  'gate4b.currency_required':             'Please select a currency.',
  'gate4b.visibility_required':           'Please select a visibility option.',
  'gate4b.trash_reason_required':         'Please select a reason.',

  'gate4b.property_not_found':            'Property not found or no longer available.',
  'gate4b.owner_contact_not_found':       'Selected owner contact was not found.',
  'gate4b.area_unknown':                  'Selected area was not found.',

  'gate4b.property_in_trash':             'This property is in trash. Restore it before continuing.',
  'gate4b.property_already_trashed':      'This property is already in trash.',
  'gate4b.property_not_trashed':          'This property is not in trash.',
  'gate4b.owner_contact_wrong_workspace': 'Selected owner contact belongs to another workspace.',
  'gate4b.owner_contact_trashed':         'Selected owner contact is in trash.',
  'gate4b.area_inactive':                 'Selected area is no longer available.',

  'gate4b.title_too_long':                'Title is too long.',
  'gate4b.status_unknown':                'That status is not allowed.',
  'gate4b.price_negative':                'Price cannot be negative.',
  'gate4b.gross_sqm_negative':            'Gross area cannot be negative.',
  'gate4b.net_sqm_negative':              'Net area cannot be negative.',
  'gate4b.net_gt_gross':                  'Net area cannot exceed gross area.',
  'gate4b.total_floors_negative':         'Total floors cannot be negative.',
  'gate4b.floor_gt_total':                'Floor cannot exceed total floors.',
  'gate4b.floor_label_too_long':          'Floor label is too long.',
  'gate4b.update_field_invalid':          'One or more fields are invalid.',

  'gate4b.status_default_missing':        'Default property status is not configured.',
  'gate4b.helper_signature_drift':        'Server configuration is out of date.',
  'gate4b.helper_missing':                'Server configuration is incomplete.',
  'gate4b.table_missing':                 'Server configuration is incomplete.',

  'gate4b.internal_error':                'Something went wrong. Please try again.',
};

/** Mirrors gate4b-errors.server.ts KNOWN. Verified by gate4b-ui-static.test.ts. */
export const KNOWN: ReadonlySet<string> = new Set(Object.keys(MESSAGES));

export function mapGate4bApiErrorCode(code: string | undefined | null): string {
  const safe = code && KNOWN.has(code) ? code : 'gate4b.internal_error';
  return MESSAGES[safe];
}

export type Gate4bApiResult<T> = T | { error: { code: string } };

export function isGate4bApiError<T>(
  r: Gate4bApiResult<T>,
): r is { error: { code: string } } {
  return !!r && typeof r === 'object' && 'error' in r && !!(r as { error?: unknown }).error;
}

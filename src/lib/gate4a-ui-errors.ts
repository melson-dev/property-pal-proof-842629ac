// Gate 4A — stable API error code -> user-facing message.
//
// Pure mapping. No PII, no SQLSTATE, no raw DB strings. Unknown codes fall
// back to gate4a.internal_error.
//
// The KNOWN set MUST equal the KNOWN set exported by
// gate4a-errors.server.ts. A static test (gate4a-ui-static.test.ts)
// asserts set-equality and fails if either drifts.
//
// English fallback only for now. i18n wiring happens with the Gate 4A UI
// PR (not in scope here). UI work is intentionally not started yet.

const MESSAGES: Record<string, string> = {
  'gate4a.not_workspace_member':
    "You don't have access to this workspace.",
  'gate4a.not_owner':
    "You can only modify customer requests you own.",
  'gate4a.customer_required':
    'A customer is required.',
  'gate4a.customer_not_found':
    'Customer not found or no longer available.',
  'gate4a.customer_trashed':
    'This customer is in trash. Restore it before continuing.',
  'gate4a.request_required':
    'A request is required.',
  'gate4a.request_not_found':
    'Request not found or no longer available.',
  'gate4a.request_in_trash':
    'This request is in trash. Restore it before continuing.',
  'gate4a.request_already_trashed':
    'This request is already in trash.',
  'gate4a.request_not_trashed':
    'This request is not in trash.',
  'gate4a.workspace_required':
    'A workspace is required.',
  'gate4a.visibility_required':
    'Please select a visibility option.',
  'gate4a.trash_reason_required':
    'Please select a reason.',
  'gate4a.budget_range_invalid':
    'Budget range is invalid.',
  'gate4a.sqm_range_invalid':
    'Square-meter range is invalid.',
  'gate4a.update_field_invalid':
    'One or more fields are invalid.',
  'gate4a.status_invalid_slug':
    'That status is not allowed.',
  'gate4a.status_deprecated':
    'That status is no longer available.',
  'gate4a.areas_overlap':
    'Preferred and excluded area sets overlap.',
  'gate4a.areas_cap_exceeded':
    'Too many areas selected.',
  'gate4a.area_weight_out_of_range':
    'Area weight is out of range.',
  'gate4a.area_deleted':
    'Selected area is no longer available.',
  'gate4a.features_overlap':
    'Required and excluded feature sets overlap.',
  'gate4a.features_cap_exceeded':
    'Too many features selected.',
  'gate4a.feature_deprecated':
    'Selected feature is no longer available.',
  'gate4a.vocab_wrong_category':
    'Selected option is the wrong category.',
  'gate4a.vocab_cap_exceeded':
    'Too many options selected.',
  'gate4a.internal_error':
    'Something went wrong. Please try again.',
};

/** Mirrors gate4a-errors.server.ts KNOWN. Verified by gate4a-ui-static.test.ts. */
export const KNOWN: ReadonlySet<string> = new Set(Object.keys(MESSAGES));

export function mapGate4aApiErrorCode(code: string | undefined | null): string {
  const safe = code && KNOWN.has(code) ? code : 'gate4a.internal_error';
  return MESSAGES[safe];
}

export type Gate4aApiResult<T> = T | { error: { code: string } };

export function isGate4aApiError<T>(
  r: Gate4aApiResult<T>,
): r is { error: { code: string } } {
  return !!r && typeof r === 'object' && 'error' in r && !!(r as { error?: unknown }).error;
}

// Gate 3F — stable API error code -> user-facing i18n key.
// Pure mapping. No PII, no SQLSTATE, no raw DB strings. Unknown codes fall back to INTERNAL.

import { t, type CrmKey } from './i18n/crm';

const KNOWN_CODES = new Set<string>([
  'ROW_NOT_FOUND',
  'FORBIDDEN',
  'WORKSPACE_MISMATCH',
  'CONTACT_IS_TRASHED',
  'CONTACT_HAS_ACTIVE_CUSTOMER',
  'DUPLICATE_ACTIVE_CUSTOMER',
  'REASON_REQUIRED',
  'INTERNAL',
]);

export function mapApiErrorCode(code: string | undefined | null): string {
  const safe = code && KNOWN_CODES.has(code) ? code : 'INTERNAL';
  return t(`error.${safe}` as CrmKey);
}

export type ApiResult<T> = T | { error: { code: string } };

export function isApiError<T>(r: ApiResult<T>): r is { error: { code: string } } {
  return !!r && typeof r === 'object' && 'error' in r && !!(r as { error?: unknown }).error;
}

// Gate 3F — toast helper for stable API error codes.
// UI never shows raw error messages, SQLSTATE, constraints, or error objects.

import { toast } from 'sonner';
import { mapApiErrorCode, isApiError, type ApiResult } from '@/lib/gate3-ui-errors';
import { t } from '@/lib/i18n/crm';

export function toastApiError(code: string | undefined | null): void {
  toast.error(mapApiErrorCode(code));
}

export function toastUnknownError(): void {
  toast.error(mapApiErrorCode('INTERNAL'));
}

export function toastSuccess(message?: string): void {
  toast.success(message ?? t('common.success'));
}

// Helper: handle a server-fn result envelope from gate3D mutations.
// Returns the success payload, or null when an error was already toasted.
export function handleApiResult<T>(result: ApiResult<T>): T | null {
  if (isApiError(result)) {
    toastApiError(result.error.code);
    return null;
  }
  return result;
}

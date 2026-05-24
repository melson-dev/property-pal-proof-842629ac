// Gate 4B — UI errors: set-equality with server KNOWN.
import { describe, it, expect } from 'vitest';
import { KNOWN as SERVER_KNOWN } from '../gate4b-errors.server';
import { KNOWN as UI_KNOWN, mapGate4bApiErrorCode } from '../gate4b-ui-errors';

describe('gate4b UI errors', () => {
  it('UI KNOWN set equals server KNOWN set', () => {
    expect([...UI_KNOWN].sort()).toEqual([...SERVER_KNOWN].sort());
  });
  it('falls back to internal_error message for unknown codes', () => {
    const expected = mapGate4bApiErrorCode('gate4b.internal_error');
    expect(mapGate4bApiErrorCode('not-a-real-code')).toBe(expected);
    expect(mapGate4bApiErrorCode(undefined)).toBe(expected);
  });
  it('returns a non-empty message for every known code', () => {
    for (const k of UI_KNOWN) {
      const msg = mapGate4bApiErrorCode(k);
      expect(typeof msg).toBe('string');
      expect(msg.length).toBeGreaterThan(0);
    }
  });
});

// Gate 4A — UI errors: set-equality with server KNOWN.
import { describe, it, expect } from 'vitest';
import { KNOWN as SERVER_KNOWN } from '../gate4a-errors.server';
import { KNOWN as UI_KNOWN, mapGate4aApiErrorCode } from '../gate4a-ui-errors';

describe('gate4a UI errors', () => {
  it('UI KNOWN set equals server KNOWN set', () => {
    expect([...UI_KNOWN].sort()).toEqual([...SERVER_KNOWN].sort());
  });
  it('falls back to internal_error message for unknown codes', () => {
    const expected = mapGate4aApiErrorCode('gate4a.internal_error');
    expect(mapGate4aApiErrorCode('not-a-real-code')).toBe(expected);
    expect(mapGate4aApiErrorCode(undefined)).toBe(expected);
  });
  it('returns a non-empty message for every known code', () => {
    for (const k of UI_KNOWN) {
      const msg = mapGate4aApiErrorCode(k);
      expect(typeof msg).toBe('string');
      expect(msg.length).toBeGreaterThan(0);
    }
  });
});

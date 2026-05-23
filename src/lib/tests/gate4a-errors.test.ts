// Gate 4A — typed error mapper unit tests.
import { describe, it, expect } from 'vitest';
import {
  mapGate4aRpcError,
  extractGate4aCode,
  KNOWN,
  Gate4aApiError,
} from '../gate4a-errors.server';

describe('extractGate4aCode', () => {
  it('extracts the leading namespaced token', () => {
    expect(extractGate4aCode({ message: 'gate4a.not_owner: detail leak' })).toBe('not_owner');
  });
  it('returns undefined for unrelated messages', () => {
    expect(extractGate4aCode({ message: 'syntax error at or near "BEGIN"' })).toBeUndefined();
    expect(extractGate4aCode(null)).toBeUndefined();
  });
});

describe('mapGate4aRpcError', () => {
  it('maps known tokens to expected http status', () => {
    expect(mapGate4aRpcError({ message: 'gate4a.not_workspace_member' }).httpStatus).toBe(403);
    expect(mapGate4aRpcError({ message: 'gate4a.request_not_found' }).httpStatus).toBe(404);
    expect(mapGate4aRpcError({ message: 'gate4a.request_in_trash' }).httpStatus).toBe(409);
    expect(mapGate4aRpcError({ message: 'gate4a.budget_range_invalid' }).httpStatus).toBe(400);
  });

  it('returns namespaced code in response JSON', () => {
    const e = mapGate4aRpcError({ message: 'gate4a.not_owner: anything' });
    expect(e.toResponseJSON()).toEqual({ code: 'gate4a.not_owner' });
  });

  it('collapses unknown messages to gate4a.internal_error 500', () => {
    const e = mapGate4aRpcError({ message: 'permission denied for relation x' });
    expect(e).toBeInstanceOf(Gate4aApiError);
    expect(e.httpStatus).toBe(500);
    expect(e.code).toBe('gate4a.internal_error');
  });

  it('never leaks the raw PG message in code', () => {
    const e = mapGate4aRpcError({ message: 'gate4a.not_owner: secret=abc123' });
    expect(e.code).not.toMatch(/secret|abc123/);
  });
});

describe('KNOWN set', () => {
  it('contains exactly 28 codes (27 typed + internal_error)', () => {
    expect(KNOWN.size).toBe(28);
  });
  it('every code is namespaced under gate4a.', () => {
    for (const k of KNOWN) expect(k.startsWith('gate4a.')).toBe(true);
  });
});

// Gate 4B — typed error mapper unit tests.
import { describe, it, expect } from 'vitest';
import {
  mapGate4bRpcError,
  extractGate4bCode,
  KNOWN,
  Gate4bApiError,
} from '../gate4b-errors.server';

describe('extractGate4bCode', () => {
  it('extracts the leading namespaced token', () => {
    expect(extractGate4bCode({ message: 'gate4b.not_owner: detail leak' })).toBe('not_owner');
  });
  it('returns undefined for unrelated messages', () => {
    expect(extractGate4bCode({ message: 'syntax error at or near "BEGIN"' })).toBeUndefined();
    expect(extractGate4bCode(null)).toBeUndefined();
  });
});

describe('mapGate4bRpcError', () => {
  it('maps known tokens to expected http status', () => {
    expect(mapGate4bRpcError({ message: 'gate4b.not_workspace_member' }).httpStatus).toBe(403);
    expect(mapGate4bRpcError({ message: 'gate4b.property_not_found' }).httpStatus).toBe(404);
    expect(mapGate4bRpcError({ message: 'gate4b.property_in_trash' }).httpStatus).toBe(409);
    expect(mapGate4bRpcError({ message: 'gate4b.net_gt_gross' }).httpStatus).toBe(400);
    expect(mapGate4bRpcError({ message: 'gate4b.helper_missing' }).httpStatus).toBe(500);
  });

  it('returns namespaced code in response JSON', () => {
    const e = mapGate4bRpcError({ message: 'gate4b.not_owner: anything' });
    expect(e.toResponseJSON()).toEqual({ code: 'gate4b.not_owner' });
  });

  it('collapses unknown messages to gate4b.internal_error 500', () => {
    const e = mapGate4bRpcError({ message: 'permission denied for relation x' });
    expect(e).toBeInstanceOf(Gate4bApiError);
    expect(e.httpStatus).toBe(500);
    expect(e.code).toBe('gate4b.internal_error');
  });

  it('never leaks the raw PG message in code', () => {
    const e = mapGate4bRpcError({ message: 'gate4b.not_owner: secret=abc123' });
    expect(e.code).not.toMatch(/secret|abc123/);
  });
});

describe('KNOWN set', () => {
  it('every code is namespaced under gate4b.', () => {
    for (const k of KNOWN) expect(k.startsWith('gate4b.')).toBe(true);
  });
  it('includes internal_error fallback', () => {
    expect(KNOWN.has('gate4b.internal_error')).toBe(true);
  });
  it('size is at least 30 (29 typed + internal_error)', () => {
    expect(KNOWN.size).toBeGreaterThanOrEqual(30);
  });
});

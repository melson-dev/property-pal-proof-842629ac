// Gate 2B cron route tests — HMAC fail-closed behavior.
import { describe, it, expect, beforeAll, afterAll, vi } from 'vitest';
import { createHmac } from 'node:crypto';
import { Route as CronRoute } from '../cleanup-temp-uploads';
import { admin } from '../../../../../lib/tests/_fixture';

type Handler = (args: { request: Request }) => Promise<Response>;
const POST = (CronRoute.options as unknown as {
  server: { handlers: { POST: Handler } };
}).server.handlers.POST;

function makeReq(body: string, signature: string | null) {
  const headers: Record<string, string> = { 'content-type': 'application/json' };
  if (signature !== null) headers['x-cron-signature'] = signature;
  return new Request('https://test.local/api/public/cron/cleanup-temp-uploads', {
    method: 'POST',
    headers,
    body,
  });
}

describe('cron route /api/public/cron/cleanup-temp-uploads', () => {
  const ORIGINAL = process.env.CRON_HMAC_SECRET;

  afterAll(() => {
    if (ORIGINAL === undefined) delete process.env.CRON_HMAC_SECRET;
    else process.env.CRON_HMAC_SECRET = ORIGINAL;
  });

  it('T2B-12: missing CRON_HMAC_SECRET → 503, no cleanup, no event', async () => {
    delete process.env.CRON_HMAC_SECRET;
    const before = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.cleanup_temp');

    const res = await POST({ request: makeReq('{}', 'whatever') });
    expect(res.status).toBe(503);
    const body = await res.json();
    expect(body.error.code).toBe('cron_not_configured');

    const after = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.cleanup_temp');
    expect(after.count).toBe(before.count);
  });

  it('T2B-13: empty CRON_HMAC_SECRET → 503', async () => {
    process.env.CRON_HMAC_SECRET = '';
    const res = await POST({ request: makeReq('{}', 'sig') });
    expect(res.status).toBe(503);
  });

  it('T2B-14: invalid HMAC → 401, no cleanup, no event', async () => {
    process.env.CRON_HMAC_SECRET = 'test-secret-' + Math.random();
    const before = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.cleanup_temp');

    const res = await POST({ request: makeReq('{}', 'deadbeef') });
    expect(res.status).toBe(401);
    const body = await res.json();
    expect(body.error.code).toBe('invalid_signature');

    const after = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.cleanup_temp');
    expect(after.count).toBe(before.count);
  });

  it('T2B-15: missing signature header → 401', async () => {
    process.env.CRON_HMAC_SECRET = 'test-secret-x';
    const res = await POST({ request: makeReq('{}', null) });
    expect(res.status).toBe(401);
  });

  it('valid HMAC → 200, performs cleanup, records event (best-effort)', async () => {
    const secret = 'valid-secret-' + Math.random();
    process.env.CRON_HMAC_SECRET = secret;
    const body = JSON.stringify({ trigger: 'test' });
    const sig = createHmac('sha256', secret).update(body).digest('hex');

    const before = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.cleanup_temp');

    const res = await POST({ request: makeReq(body, sig) });
    expect(res.status).toBe(200);
    const data = await res.json();
    expect(typeof data.expired_intents).toBe('number');
    expect(typeof data.validated_reaped).toBe('number');
    expect(typeof data.deleted_objects).toBe('number');

    const after = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.cleanup_temp');
    expect((after.count ?? 0) - (before.count ?? 0)).toBeGreaterThanOrEqual(1);
  });
});

// silence "unused" if vi isn't referenced in this file
void vi;

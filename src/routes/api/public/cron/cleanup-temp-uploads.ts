// HMAC-verified cron route for Gate 2B temp-upload cleanup.
// Fails closed when CRON_HMAC_SECRET is missing.
// Never include signed_upload_url, signed read url, token, or provider response body
// in thrown errors, logs, events, or test snapshots.
import { createFileRoute } from '@tanstack/react-router';
import { createHmac, timingSafeEqual } from 'node:crypto';

export const Route = createFileRoute('/api/public/cron/cleanup-temp-uploads')({
  component: () => null,
  server: {
    handlers: {
      POST: async ({ request }) => {
        const secret = process.env.CRON_HMAC_SECRET;
        if (!secret || secret.length === 0) {
          return Response.json(
            { error: { code: 'cron_not_configured', message: 'cron_not_configured' } },
            { status: 503 },
          );
        }

        const sigHeader = request.headers.get('x-cron-signature') ?? '';
        const body = await request.text();
        const expected = createHmac('sha256', secret).update(body).digest('hex');

        let ok = false;
        try {
          const a = Buffer.from(sigHeader, 'utf8');
          const b = Buffer.from(expected, 'utf8');
          ok = a.length === b.length && timingSafeEqual(a, b);
        } catch {
          ok = false;
        }
        if (!ok) {
          return Response.json(
            { error: { code: 'invalid_signature', message: 'invalid_signature' } },
            { status: 401 },
          );
        }

        const { runCleanupTempUploads } = await import('@/lib/storage.server');
        try {
          const result = await runCleanupTempUploads();
          return Response.json(result, { status: 200 });
        } catch (e) {
          console.error('[cleanup-temp-uploads] failed', (e as Error)?.message);
          return Response.json(
            { error: { code: 'internal_error', message: 'internal_error' } },
            { status: 500 },
          );
        }
      },
    },
  },
});

// Gate 2B — STRICT-AUDIT failure tests.
// Uses vi.mock hoisting with a toggle flag so other tests in the file can
// exercise the real audit path while the marked tests force a failure.
import { describe, it, expect, beforeAll, afterAll, vi } from 'vitest';

const ctrl: { fail: 'none' | 'strict' } = { fail: 'none' };

vi.mock('@/lib/app-events.server', async () => {
  const actual = await vi.importActual<typeof import('@/lib/app-events.server')>(
    '@/lib/app-events.server',
  );
  return {
    ...actual,
    recordEventStrict: async (args: Parameters<typeof actual.recordEventStrict>[0]) => {
      if (ctrl.fail === 'strict') {
        throw new Error(`audit_insert_failed:${args.event_type}`);
      }
      return actual.recordEventStrict(args);
    },
  };
});

// Imports MUST come after vi.mock so the mocked binding propagates.
import { setupFixture, teardownFixture, ctxFor, admin, type Fixture } from './_fixture';
import {
  handleUploadInit,
  handleSignedReadUrl,
  StorageFnError,
} from '../storage.server';
import { TEMP_BUCKET } from '../storage.constants';

let F: Fixture;

beforeAll(async () => {
  F = await setupFixture();
});
afterAll(async () => {
  ctrl.fail = 'none';
  await teardownFixture();
});

function uploadInput(workspace_id: string) {
  return {
    target_kind: 'workspace_temp_upload' as const,
    target_payload: { workspace_id },
    mime: 'image/png' as const,
    size_bytes: 4,
  };
}

describe('uploadInit strict audit failure', () => {
  it('T2B-8 / T2B-9: audit failure → 500, intent deleted, no signed URL leaked', async () => {
    const before = await admin
      .from('storage_upload_intents')
      .select('id', { count: 'exact', head: true })
      .eq('workspace_id', F.ws1.id);
    const eventsBefore = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.upload_init')
      .eq('workspace_id', F.ws1.id);

    ctrl.fail = 'strict';
    let thrown: unknown;
    try {
      await handleUploadInit(uploadInput(F.ws1.id), ctxFor(F.agent));
    } catch (e) {
      thrown = e;
    } finally {
      ctrl.fail = 'none';
    }

    expect(thrown).toBeInstanceOf(StorageFnError);
    const se = thrown as StorageFnError;
    expect(se.status).toBe(500);
    expect(se.code).toBe('internal_error');

    // No signed URL or provider artifact in the thrown error.
    const dump = JSON.stringify({
      message: se.message,
      stack: se.stack,
      code: se.code,
    });
    expect(dump).not.toMatch(/signed|token|signature/i);
    expect(dump).not.toContain('storage/v1/object');

    // Intent row deleted by compensating cleanup.
    const after = await admin
      .from('storage_upload_intents')
      .select('id', { count: 'exact', head: true })
      .eq('workspace_id', F.ws1.id);
    expect(after.count).toBe(before.count);

    // No storage.upload_init audit row was inserted.
    const eventsAfter = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.upload_init')
      .eq('workspace_id', F.ws1.id);
    expect(eventsAfter.count).toBe(eventsBefore.count);
  });
});

describe('signedReadUrl strict audit failure', () => {
  it('T2B-10: audit failure → 500, response contains no url field', async () => {
    // Init + put object so createSignedUrl would otherwise succeed.
    const init = (await handleUploadInit(uploadInput(F.ws1.id), ctxFor(F.agent))) as {
      temp_object_key: string;
      signed_upload_url: string;
    };
    await fetch(init.signed_upload_url, {
      method: 'PUT',
      headers: { 'Content-Type': 'image/png', 'x-upsert': 'true' },
      body: new Blob([new Uint8Array([1, 2, 3, 4])], { type: 'image/png' }),
    });

    const eventsBefore = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.signed_url_issued')
      .eq('subject_id', init.temp_object_key);

    ctrl.fail = 'strict';
    let thrown: unknown;
    let res: unknown;
    try {
      res = await handleSignedReadUrl(
        { bucket: TEMP_BUCKET, object_key: init.temp_object_key },
        ctxFor(F.agent),
      );
    } catch (e) {
      thrown = e;
    } finally {
      ctrl.fail = 'none';
    }

    expect(res).toBeUndefined();
    expect(thrown).toBeInstanceOf(StorageFnError);
    const se = thrown as StorageFnError;
    expect(se.status).toBe(500);

    const dump = JSON.stringify({ message: se.message, code: se.code });
    expect(dump).not.toContain('storage/v1/object');
    expect(dump).not.toMatch(/eyJ[A-Za-z0-9_-]{10,}/); // no JWT-like signed token

    const eventsAfter = await admin
      .from('app_events')
      .select('id', { count: 'exact', head: true })
      .eq('event_type', 'storage.signed_url_issued')
      .eq('subject_id', init.temp_object_key);
    expect(eventsAfter.count).toBe(eventsBefore.count);
  });
});

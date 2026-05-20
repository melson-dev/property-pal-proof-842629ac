// Shared test fixture: 4 dev personas + 2 workspaces, RLS-scoped clients.
// Seeded in beforeAll via supabaseAdmin, torn down in afterAll.
//
// Personas (per workspace WS1):
//   p_owner   — owner role on WS1
//   p_admin   — admin role on WS1
//   p_agent   — agent role on WS1
//   p_viewer  — viewer role on WS1
// WS2 has only p_owner_b (separate user) for cross-workspace isolation.
//
// NOTE: Does NOT run the bootstrap/admin seed.
//       Does NOT change migrations.
//       Does NOT touch the existing 3 workspaces seeded by bootstrap.

import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { randomUUID } from 'node:crypto';

const SUPABASE_URL = process.env.SUPABASE_URL ?? process.env.VITE_SUPABASE_URL!;
const ANON_KEY =
  process.env.SUPABASE_PUBLISHABLE_KEY ?? process.env.VITE_SUPABASE_PUBLISHABLE_KEY!;
const SERVICE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY!;

if (!SUPABASE_URL || !ANON_KEY || !SERVICE_KEY) {
  throw new Error('test fixture: missing SUPABASE_URL / publishable / service key');
}

export const admin = createClient(SUPABASE_URL, SERVICE_KEY, {
  auth: { autoRefreshToken: false, persistSession: false },
});

export type Persona = {
  label: string;
  userId: string;
  email: string;
  password: string;
  accessToken: string;
  client: SupabaseClient;
};

export type Fixture = {
  ws1: { id: string; slug: string };
  ws2: { id: string; slug: string };
  owner: Persona;
  adminP: Persona;
  agent: Persona;
  viewer: Persona;
  ownerB: Persona;
};

const created: { users: string[]; workspaces: string[] } = { users: [], workspaces: [] };

async function createPersona(label: string): Promise<Persona> {
  const email = `g2btest+${label}+${randomUUID().slice(0, 8)}@example.test`;
  const password = `Pw_${randomUUID()}`;
  const { data, error } = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    user_metadata: { gate2b_test: true, label },
  });
  if (error || !data.user) throw new Error(`createUser failed: ${error?.message}`);
  const userId = data.user.id;
  created.users.push(userId);

  // Profile is auto-created by handle_new_user trigger if present; ensure it exists.
  await admin
    .from('profiles')
    .upsert({ id: userId, display_name: label } as never, { onConflict: 'id' });

  // Sign in via password to obtain a real access token.
  const signClient = createClient(SUPABASE_URL, ANON_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: sess, error: signErr } = await signClient.auth.signInWithPassword({
    email,
    password,
  });
  if (signErr || !sess.session) throw new Error(`signIn failed: ${signErr?.message}`);
  const accessToken = sess.session.access_token;

  const client = createClient(SUPABASE_URL, ANON_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
    global: { headers: { Authorization: `Bearer ${accessToken}` } },
  });

  return { label, userId, email, password, accessToken, client };
}

async function createWorkspace(ownerUserId: string, name: string): Promise<{ id: string; slug: string }> {
  const slug = `ws_${randomUUID().replace(/-/g, '').slice(0, 12)}`;
  const { data, error } = await admin
    .from('workspaces')
    .insert({ name, slug, owner_user_id: ownerUserId, is_personal: false } as never)
    .select('id, slug')
    .single();
  if (error || !data) throw new Error(`createWorkspace failed: ${error?.message}`);
  created.workspaces.push((data as { id: string }).id);
  return data as { id: string; slug: string };
}

async function addMember(workspace_id: string, user_id: string, role: string) {
  const { error } = await admin
    .from('workspace_members')
    .insert({ workspace_id, user_id, role } as never);
  if (error) throw new Error(`addMember failed (${role}): ${error.message}`);
}

let cached: Fixture | null = null;

export async function setupFixture(): Promise<Fixture> {
  if (cached) return cached;

  const owner = await createPersona('owner');
  const adminP = await createPersona('admin');
  const agent = await createPersona('agent');
  const viewer = await createPersona('viewer');
  const ownerB = await createPersona('ownerB');

  const ws1 = await createWorkspace(owner.userId, 'G2B Test WS1');
  const ws2 = await createWorkspace(ownerB.userId, 'G2B Test WS2');

  // owner is owner via workspaces.owner_user_id, but membership row required for
  // current_user_is_workspace_member() to return true.
  await addMember(ws1.id, owner.userId, 'owner');
  await addMember(ws1.id, adminP.userId, 'admin');
  await addMember(ws1.id, agent.userId, 'agent');
  await addMember(ws1.id, viewer.userId, 'viewer');
  await addMember(ws2.id, ownerB.userId, 'owner');

  cached = { ws1, ws2, owner, adminP, agent, viewer, ownerB };
  return cached;
}

export async function teardownFixture(): Promise<void> {
  // Best-effort: clear app_events / intents / rate_limits / members / workspaces / users we created.
  for (const wsId of created.workspaces) {
    await admin.from('app_events').delete().eq('workspace_id', wsId);
    await admin.from('storage_upload_intents').delete().eq('workspace_id', wsId);
    await admin.from('rate_limit_counters').delete().eq('workspace_id', wsId);
    await admin.from('workspace_members').delete().eq('workspace_id', wsId);
    await admin.from('workspaces').delete().eq('id', wsId);
  }
  for (const uid of created.users) {
    await admin.from('profiles').delete().eq('id', uid);
    try {
      await admin.auth.admin.deleteUser(uid);
    } catch {
      /* ignore */
    }
  }
  created.users.length = 0;
  created.workspaces.length = 0;
  cached = null;
}

// Build a server-fn-style context for a persona.
export function ctxFor(p: Persona) {
  return { supabase: p.client, userId: p.userId };
}

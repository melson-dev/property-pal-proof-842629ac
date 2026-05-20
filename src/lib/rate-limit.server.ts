// SERVER-ONLY. Service-role-only wrapper around public.server_consume_rate_limit.
import { supabaseAdmin } from '@/integrations/supabase/client.server';

export type RateKey =
  | 'storage.signed_url.read'
  | 'storage.signed_url.write'
  | 'storage.upload_init';

const LIMITS: Record<RateKey, { limit: number; window_seconds: number }> = {
  'storage.upload_init': { limit: 200, window_seconds: 3600 },
  'storage.signed_url.read': { limit: 600, window_seconds: 3600 },
  'storage.signed_url.write': { limit: 200, window_seconds: 3600 },
};

export async function consumeRateLimit(workspace_id: string, key: RateKey): Promise<boolean> {
  const cfg = LIMITS[key];
  const { data, error } = await supabaseAdmin.rpc('server_consume_rate_limit', {
    _ws: workspace_id,
    _key: key,
    _limit: cfg.limit,
    _window_seconds: cfg.window_seconds,
  });
  if (error) throw new Error(`rate_limit_check_failed:${error.message}`);
  return data === true;
}

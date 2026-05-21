// Gate 3F — workspace members list for assign picker.
// SELECT under RLS only. Falls back to shortened user id when profile.display_name
// is not visible (profile RLS = self or platform admin).

import { useQuery } from '@tanstack/react-query';
import { supabase } from '@/integrations/supabase/client';

export type WorkspaceMemberOption = {
  user_id: string;
  role: string;
  label: string;
};

function shortId(id: string): string {
  return id.slice(0, 8);
}

export function useWorkspaceMembers(workspaceId: string | undefined) {
  return useQuery<WorkspaceMemberOption[]>({
    queryKey: ['workspace-members', workspaceId],
    enabled: !!workspaceId,
    queryFn: async () => {
      if (!workspaceId) return [];
      const { data: members, error } = await supabase
        .from('workspace_members')
        .select('user_id, role')
        .eq('workspace_id', workspaceId);
      if (error) throw error;
      const ids = (members ?? []).map((m) => m.user_id);
      if (ids.length === 0) return [];
      // profiles RLS may only return current user; missing rows fall back to short id.
      const { data: profiles } = await supabase
        .from('profiles')
        .select('id, display_name')
        .in('id', ids);
      const byId = new Map<string, string | null>();
      for (const p of profiles ?? []) byId.set(p.id, p.display_name ?? null);
      return (members ?? []).map((m) => ({
        user_id: m.user_id,
        role: m.role,
        label: byId.get(m.user_id) || `user:${shortId(m.user_id)}`,
      }));
    },
    staleTime: 30_000,
  });
}

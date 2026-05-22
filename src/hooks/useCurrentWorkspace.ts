// Gate 3F — current workspace + role hooks.
// Reads workspace_members under RLS. Client-side role is for UI gating only;
// real authorization lives in RLS + server functions.

import { useQuery } from '@tanstack/react-query';
import { supabase } from '@/integrations/supabase/client';

export type WorkspaceMembership = {
  workspace_id: string;
  role: 'owner' | 'admin' | 'member' | 'viewer' | string;
  is_personal: boolean;
  member_count: number;
};

export function useCurrentWorkspace() {
  return useQuery<WorkspaceMembership | null>({
    queryKey: ['current-workspace'],
    queryFn: async () => {
      const { data: userRes } = await supabase.auth.getUser();
      const uid = userRes?.user?.id;
      if (!uid) return null;
      const { data, error } = await supabase
        .from('workspace_members')
        .select('workspace_id, role')
        .eq('user_id', uid)
        .limit(1);
      if (error) throw error;
      if (!data || data.length === 0) return null;
      const row = data[0];

      const [{ data: ws }, { count }] = await Promise.all([
        supabase
          .from('workspaces')
          .select('is_personal')
          .eq('id', row.workspace_id)
          .maybeSingle(),
        supabase
          .from('workspace_members')
          .select('user_id', { count: 'exact', head: true })
          .eq('workspace_id', row.workspace_id),
      ]);

      return {
        workspace_id: row.workspace_id,
        role: row.role,
        is_personal: !!ws?.is_personal,
        member_count: count ?? 1,
      } as WorkspaceMembership;
    },
    staleTime: 60_000,
  });
}

const ADMIN_ROLES = new Set(['owner', 'admin']);
export function isAdminRole(role?: string | null): boolean {
  return !!read(role) && ADMIN_ROLES.has(role as string);
}
function read(v?: string | null) {
  return v;
}

export function isSoloWorkspace(ws?: WorkspaceMembership | null): boolean {
  return !!ws && ws.is_personal === true && ws.member_count === 1;
}

// Gate 3F — current workspace + role hooks.
// Reads workspace_members under RLS. Client-side role is for UI gating only;
// real authorization lives in RLS + server functions.

import { useQuery } from '@tanstack/react-query';
import { supabase } from '@/integrations/supabase/client';

export type WorkspaceMembership = {
  workspace_id: string;
  role: 'owner' | 'admin' | 'member' | 'viewer' | string;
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
      return data[0] as WorkspaceMembership;
    },
    staleTime: 60_000,
  });
}

const ADMIN_ROLES = new Set(['owner', 'admin']);
export function isAdminRole(role?: string | null): boolean {
  return !!role && ADMIN_ROLES.has(role);
}

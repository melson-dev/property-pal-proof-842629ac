// Gate 3F — Contacts list.

import { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Link } from '@tanstack/react-router';
import { supabase } from '@/integrations/supabase/client';
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { Tabs, TabsList, TabsTrigger } from '@/components/ui/tabs';
import { Input } from '@/components/ui/input';
import { Badge } from '@/components/ui/badge';
import { ContactCreateDialog } from './ContactCreateDialog';
import { useCurrentWorkspace, isAdminRole, isSoloWorkspace } from '@/hooks/useCurrentWorkspace';
import { t } from '@/lib/i18n/crm';

type Row = {
  id: string;
  display_name: string;
  kind: string;
  primary_email: string | null;
  primary_phone_raw: string | null;
  created_at: string;
};

export function ContactsList() {
  const ws = useCurrentWorkspace();
  const workspaceId = ws.data?.workspace_id;
  const admin = isAdminRole(ws.data?.role);
  const solo = isSoloWorkspace(ws.data);
  const [tab, setTab] = useState<'active' | 'trash'>('active');
  const [search, setSearch] = useState('');

  const q = useQuery<Row[]>({
    queryKey: ['contacts', workspaceId, tab, search],
    enabled: !!workspaceId,
    queryFn: async () => {
      let query = supabase
        .from('contacts')
        .select('id, display_name, kind, primary_email, primary_phone_raw, created_at')
        .eq('workspace_id', workspaceId!)
        .order('created_at', { ascending: false })
        .limit(200);
      query = tab === 'active' ? query.is('deleted_at', null) : query.not('deleted_at', 'is', null);
      if (search.trim()) {
        query = query.ilike('display_name', `%${search.trim()}%`);
      }
      const { data, error } = await query;
      if (error) throw error;
      return (data ?? []) as Row[];
    },
  });

  if (ws.isLoading) return <div className="text-muted-foreground">{t('common.loading')}</div>;
  if (!workspaceId) return <div className="text-muted-foreground">{t('error.NO_WORKSPACE')}</div>;

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">{solo ? t('contact.title.solo') : t('contact.title')}</h1>
        <ContactCreateDialog workspaceId={workspaceId} />
      </div>

      <div className="flex items-center gap-3">
        <Tabs value={tab} onValueChange={(v) => setTab(v as 'active' | 'trash')}>
          <TabsList>
            <TabsTrigger value="active">{t('common.tab_active')}</TabsTrigger>
            {admin ? <TabsTrigger value="trash">{t('common.tab_trash')}</TabsTrigger> : null}
          </TabsList>
        </Tabs>
        <Input
          placeholder={t('common.search')}
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          className="max-w-xs"
        />
      </div>

      <div className="rounded-md border border-border">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t('contact.display_name')}</TableHead>
              <TableHead>{t('contact.kind')}</TableHead>
              <TableHead>{t('contact.primary_email')}</TableHead>
              <TableHead>{t('contact.primary_phone_raw')}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {q.isLoading ? (
              <TableRow>
                <TableCell colSpan={4} className="text-center text-muted-foreground">
                  {t('common.loading')}
                </TableCell>
              </TableRow>
            ) : (q.data ?? []).length === 0 ? (
              <TableRow>
                <TableCell colSpan={4} className="text-center text-muted-foreground">
                  {t('common.empty')}
                </TableCell>
              </TableRow>
            ) : (
              (q.data ?? []).map((r) => (
                <TableRow key={r.id}>
                  <TableCell>
                    <Link
                      to="/contacts/$contactId"
                      params={{ contactId: r.id }}
                      className="text-primary hover:underline"
                    >
                      {r.display_name}
                    </Link>
                  </TableCell>
                  <TableCell>
                    <Badge variant="secondary">{r.kind}</Badge>
                  </TableCell>
                  <TableCell>{r.primary_email ?? '—'}</TableCell>
                  <TableCell>{r.primary_phone_raw ?? '—'}</TableCell>
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </div>
    </div>
  );
}

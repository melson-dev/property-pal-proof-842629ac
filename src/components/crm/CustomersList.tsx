// Gate 3F — Customers list.

import { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Link } from '@tanstack/react-router';
import { supabase } from '@/integrations/supabase/client';
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from '@/components/ui/table';
import { Tabs, TabsList, TabsTrigger } from '@/components/ui/tabs';
import { Badge } from '@/components/ui/badge';
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { CustomerStatus, CustomerSource } from '@/lib/gate3.schemas';
import { useCurrentWorkspace, isAdminRole } from '@/hooks/useCurrentWorkspace';
import { t } from '@/lib/i18n/crm';

type Row = {
  id: string;
  contact_id: string;
  status: string;
  source: string;
  assigned_to: string | null;
  created_at: string;
  contacts: { display_name: string } | null;
};

const ALL = '__all__';

export function CustomersList() {
  const ws = useCurrentWorkspace();
  const workspaceId = ws.data?.workspace_id;
  const admin = isAdminRole(ws.data?.role);
  const [tab, setTab] = useState<'active' | 'trash'>('active');
  const [status, setStatus] = useState<string>(ALL);
  const [source, setSource] = useState<string>(ALL);

  const q = useQuery<Row[]>({
    queryKey: ['customers', workspaceId, tab, status, source],
    enabled: !!workspaceId,
    queryFn: async () => {
      let query = supabase
        .from('customers')
        .select(
          'id, contact_id, status, source, assigned_to, created_at, contacts(display_name)',
        )
        .eq('workspace_id', workspaceId!)
        .order('created_at', { ascending: false })
        .limit(200);
      query =
        tab === 'active' ? query.is('deleted_at', null) : query.not('deleted_at', 'is', null);
      if (status !== ALL) query = query.eq('status', status as never);
      if (source !== ALL) query = query.eq('source', source as never);
      const { data, error } = await query;
      if (error) throw error;
      return (data ?? []) as unknown as Row[];
    },
  });

  if (ws.isLoading) return <div className="text-muted-foreground">{t('common.loading')}</div>;
  if (!workspaceId) return <div className="text-muted-foreground">{t('error.NO_WORKSPACE')}</div>;

  return (
    <div className="space-y-4">
      <h1 className="text-2xl font-semibold">{t('customer.title')}</h1>

      <div className="flex flex-wrap items-center gap-3">
        <Tabs value={tab} onValueChange={(v) => setTab(v as 'active' | 'trash')}>
          <TabsList>
            <TabsTrigger value="active">{t('common.tab_active')}</TabsTrigger>
            {admin ? <TabsTrigger value="trash">{t('common.tab_trash')}</TabsTrigger> : null}
          </TabsList>
        </Tabs>
        <Select value={status} onValueChange={setStatus}>
          <SelectTrigger className="w-40">
            <SelectValue placeholder={t('customer.status')} />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value={ALL}>{t('customer.status')}</SelectItem>
            {CustomerStatus.options.map((s) => (
              <SelectItem key={s} value={s}>
                {s}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
        <Select value={source} onValueChange={setSource}>
          <SelectTrigger className="w-40">
            <SelectValue placeholder={t('customer.source')} />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value={ALL}>{t('customer.source')}</SelectItem>
            {CustomerSource.options.map((s) => (
              <SelectItem key={s} value={s}>
                {s}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>

      <div className="rounded-md border border-border">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t('customer.contact')}</TableHead>
              <TableHead>{t('customer.status')}</TableHead>
              <TableHead>{t('customer.source')}</TableHead>
              <TableHead>{t('customer.assigned_to')}</TableHead>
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
                      to="/customers/$customerId"
                      params={{ customerId: r.id }}
                      className="text-primary hover:underline"
                    >
                      {r.contacts?.display_name ?? r.id.slice(0, 8)}
                    </Link>
                  </TableCell>
                  <TableCell>
                    <Badge variant="secondary">{r.status}</Badge>
                  </TableCell>
                  <TableCell>
                    <Badge variant="outline">{r.source}</Badge>
                  </TableCell>
                  <TableCell className="text-muted-foreground">
                    {r.assigned_to ? r.assigned_to.slice(0, 8) : '—'}
                  </TableCell>
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </div>
    </div>
  );
}

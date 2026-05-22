// Gate 3F — Customer detail.

import { useQuery } from '@tanstack/react-query';
import { Link } from '@tanstack/react-router';
import { supabase } from '@/integrations/supabase/client';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import {
  CustomerStatusChangeAction,
  CustomerAssignAction,
  CustomerTrashAction,
  CustomerRestoreAction,
} from './CustomerActions';
import { useCurrentWorkspace, isAdminRole, isSoloWorkspace } from '@/hooks/useCurrentWorkspace';
import { useWorkspaceMembers } from '@/hooks/useWorkspaceMembers';
import { t } from '@/lib/i18n/crm';

type Detail = {
  id: string;
  workspace_id: string;
  contact_id: string;
  status: string;
  source: string;
  channel: string | null;
  assigned_to: string | null;
  account_owner_user_id: string | null;
  created_at: string;
  deleted_at: string | null;
  contacts: { id: string; display_name: string } | null;
};

export function CustomerDetail({ customerId }: { customerId: string }) {
  const ws = useCurrentWorkspace();
  const admin = isAdminRole(ws.data?.role);
  const solo = isSoloWorkspace(ws.data);
  const q = useQuery<Detail | null>({
    queryKey: ['customer', customerId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('customers')
        .select(
          'id, workspace_id, contact_id, status, source, channel, assigned_to, account_owner_user_id, created_at, deleted_at, contacts(id, display_name)',
        )
        .eq('id', customerId)
        .maybeSingle();
      if (error) throw error;
      return (data as unknown as Detail | null) ?? null;
    },
  });
  const members = useWorkspaceMembers(solo ? undefined : q.data?.workspace_id);
  const memberLabel = (uid: string | null): string => {
    if (!uid) return t('common.unassigned');
    const m = (members.data ?? []).find((x) => x.user_id === uid);
    if (!m || m.label.startsWith('user:')) return t('common.unknown_user');
    return m.label;
  };

  if (q.isLoading) return <div className="text-muted-foreground">{t('common.loading')}</div>;
  if (!q.data) return <div className="text-muted-foreground">{t('error.ROW_NOT_FOUND')}</div>;
  const c = q.data;
  const trashed = !!c.deleted_at;

  return (
    <div className="space-y-6">
      <div className="flex items-start justify-between gap-3">
        <div>
          <Link to="/customers" className="text-sm text-muted-foreground hover:underline">
            ← {t('common.back')}
          </Link>
          <h1 className="mt-1 text-2xl font-semibold">
            {c.contacts?.display_name ?? '—'}
          </h1>
          <div className="mt-1 flex items-center gap-2 text-sm text-muted-foreground">
            <Badge variant="secondary">{c.status}</Badge>
            <Badge variant="outline">{c.source}</Badge>
            {trashed ? <Badge variant="destructive">trash</Badge> : null}
          </div>
        </div>
        <div className="flex flex-wrap gap-2">
          {!trashed && <CustomerTrashAction customerId={c.id} />}
          {trashed && admin && <CustomerRestoreAction customerId={c.id} />}
        </div>
      </div>

      {!trashed && (
        <Card>
          <CardHeader>
            <CardTitle>{t('common.actions')}</CardTitle>
          </CardHeader>
          <CardContent className="grid gap-4 sm:grid-cols-2">
            <div className="space-y-1">
              <div className="text-xs uppercase tracking-wide text-muted-foreground">
                {t('customer.change_status')}
              </div>
              <CustomerStatusChangeAction customerId={c.id} current={c.status} />
            </div>
            {!solo && (
              <div className="space-y-1">
                <div className="text-xs uppercase tracking-wide text-muted-foreground">
                  {t('customer.assign')}
                </div>
                <CustomerAssignAction
                  customerId={c.id}
                  workspaceId={c.workspace_id}
                  current={c.assigned_to}
                />
              </div>
            )}
          </CardContent>
        </Card>
      )}

      <Card>
        <CardHeader>
          <CardTitle>{solo ? t('customer.title.solo') : t('customer.title')}</CardTitle>
        </CardHeader>
        <CardContent className="grid gap-2 text-sm sm:grid-cols-2">
          <Field
            label={t('customer.contact')}
            value={
              c.contacts ? (
                <Link
                  to="/contacts/$contactId"
                  params={{ contactId: c.contact_id }}
                  className="text-primary hover:underline"
                >
                  {c.contacts.display_name}
                </Link>
              ) : (
                '—'
              )
            }
          />
          <Field label={t('customer.channel')} value={c.channel ?? '—'} />
          {!solo && (
            <Field label={t('customer.assigned_to')} value={memberLabel(c.assigned_to)} />
          )}
        </CardContent>
      </Card>
    </div>
  );
}

function Field({ label, value }: { label: string; value: React.ReactNode }) {
  return (
    <div>
      <div className="text-xs uppercase tracking-wide text-muted-foreground">{label}</div>
      <div className="text-sm text-foreground">{value}</div>
    </div>
  );
}

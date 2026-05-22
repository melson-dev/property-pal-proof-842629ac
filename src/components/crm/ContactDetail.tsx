// Gate 3F — Contact detail.

import { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Link } from '@tanstack/react-router';
import { supabase } from '@/integrations/supabase/client';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { ContactEditDialog } from './ContactEditDialog';
import { ContactTrashAction, ContactRestoreAction } from './ContactTrashAction';
import { CustomerCreateFromContactDialog } from './CustomerCreateFromContactDialog';
import { useCurrentWorkspace, isAdminRole } from '@/hooks/useCurrentWorkspace';
import { t } from '@/lib/i18n/crm';

type Contact = {
  id: string;
  workspace_id: string;
  kind: string;
  first_name: string | null;
  last_name: string | null;
  company_name: string | null;
  display_name: string;
  primary_email: string | null;
  primary_phone_raw: string | null;
  created_at: string;
  deleted_at: string | null;
};

type CustomerRow = {
  id: string;
  status: string;
  source: string;
  assigned_to: string | null;
  deleted_at: string | null;
};

export function ContactDetail({ contactId }: { contactId: string }) {
  const ws = useCurrentWorkspace();
  const admin = isAdminRole(ws.data?.role);
  const [editOpen, setEditOpen] = useState(false);

  const contactQ = useQuery<Contact | null>({
    queryKey: ['contact', contactId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('contacts')
        .select(
          'id, workspace_id, kind, first_name, last_name, company_name, display_name, primary_email, primary_phone_raw, created_at, deleted_at',
        )
        .eq('id', contactId)
        .maybeSingle();
      if (error) throw error;
      return (data as Contact | null) ?? null;
    },
  });

  const customersQ = useQuery<CustomerRow[]>({
    queryKey: ['contact-customers', contactId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('customers')
        .select('id, status, source, assigned_to, deleted_at')
        .eq('contact_id', contactId)
        .order('created_at', { ascending: false });
      if (error) throw error;
      return (data ?? []) as CustomerRow[];
    },
  });

  if (contactQ.isLoading)
    return <div className="text-muted-foreground">{t('common.loading')}</div>;
  if (!contactQ.data)
    return <div className="text-muted-foreground">{t('error.ROW_NOT_FOUND')}</div>;
  const c = contactQ.data;
  const trashed = !!c.deleted_at;

  return (
    <div className="space-y-6">
      <div className="flex items-start justify-between gap-3">
        <div>
          <Link to="/contacts" className="text-sm text-muted-foreground hover:underline">
            ← {t('common.back')}
          </Link>
          <h1 className="mt-1 text-2xl font-semibold">{c.display_name}</h1>
          <div className="mt-1 flex items-center gap-2 text-sm text-muted-foreground">
            <Badge variant="secondary">{c.kind}</Badge>
            {trashed ? <Badge variant="destructive">trash</Badge> : null}
          </div>
        </div>
        <div className="flex flex-wrap gap-2">
          {!trashed && (
            <>
              <Button variant="outline" size="sm" onClick={() => setEditOpen(true)}>
                {t('common.edit')}
              </Button>
              <ContactTrashAction contactId={c.id} />
              <CustomerCreateFromContactDialog
                contactId={c.id}
                workspaceId={c.workspace_id}
              />
            </>
          )}
          {trashed && admin && <ContactRestoreAction contactId={c.id} />}
        </div>
      </div>

      <Card>
        <CardHeader>
          <CardTitle>{t('contact.title')}</CardTitle>
        </CardHeader>
        <CardContent className="grid gap-2 text-sm sm:grid-cols-2">
          <Field label={t('contact.first_name')} value={c.first_name} />
          <Field label={t('contact.last_name')} value={c.last_name} />
          <Field label={t('contact.company_name')} value={c.company_name} />
          <Field label={t('contact.primary_email')} value={c.primary_email} />
          <Field label={t('contact.primary_phone_raw')} value={c.primary_phone_raw} />
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>{t('contact.detail.linked_customers')}</CardTitle>
        </CardHeader>
        <CardContent>
          {customersQ.isLoading ? (
            <div className="text-muted-foreground">{t('common.loading')}</div>
          ) : (customersQ.data ?? []).length === 0 ? (
            <div className="text-muted-foreground">{t('common.empty')}</div>
          ) : (
            <ul className="space-y-2 text-sm">
              {(customersQ.data ?? []).map((r) => (
                <li key={r.id} className="flex items-center justify-between">
                  <Link
                    to="/customers/$customerId"
                    params={{ customerId: r.id }}
                    className="text-primary hover:underline"
                  >
                    {t('customer.open')}
                  </Link>
                  <div className="flex gap-2">
                    <Badge variant="secondary">{r.status}</Badge>
                    <Badge variant="outline">{r.source}</Badge>
                    {r.deleted_at ? <Badge variant="destructive">trash</Badge> : null}
                  </div>
                </li>
              ))}
            </ul>
          )}
        </CardContent>
      </Card>

      <ContactEditDialog
        contact={{
          id: c.id,
          kind: c.kind,
          first_name: c.first_name,
          last_name: c.last_name,
          company_name: c.company_name,
          primary_email: c.primary_email,
          primary_phone_raw: c.primary_phone_raw,
        }}
        open={editOpen}
        onOpenChange={setEditOpen}
      />
    </div>
  );
}

function Field({ label, value }: { label: string; value: string | null }) {
  return (
    <div>
      <div className="text-xs uppercase tracking-wide text-muted-foreground">{label}</div>
      <div className="text-sm text-foreground">{value || '—'}</div>
    </div>
  );
}

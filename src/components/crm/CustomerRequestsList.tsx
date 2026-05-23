// Gate 4A — Minimal Customer Requests / Talepler list.
// Defensive JSON normalization since RPC returns jsonb rows.

import { useMemo } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { toast } from 'sonner';
import { supabase } from '@/integrations/supabase/client';
import {
  listDefaultCustomerRequests,
  setCustomerRequestStatus,
  setCustomerRequestVisibility,
} from '@/lib/customer-requests.functions';
import {
  StatusSlug,
  Visibility,
  type CustomerRequestSetStatusInput,
  type CustomerRequestSetVisibilityInput,
} from '@/lib/customer-requests.schemas';
import { isGate4aApiError, mapGate4aApiErrorCode } from '@/lib/gate4a-ui-errors';
import { useCurrentWorkspace } from '@/hooks/useCurrentWorkspace';
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from '@/components/ui/table';
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { Badge } from '@/components/ui/badge';
import { t, type CrmKey } from '@/lib/i18n/crm';
import { CustomerRequestCreateDialog } from './CustomerRequestCreateDialog';

type Row = {
  id: string;
  customer_id: string;
  op_type: string;
  currency_code: string;
  budget_min: number | null;
  budget_max: number | null;
  min_gross_sqm: number | null;
  max_gross_sqm: number | null;
  visibility: string;
  status_term_id: string;
  created_at: string;
  updated_at: string;
};

function asString(v: unknown): string {
  return typeof v === 'string' ? v : '';
}
function asNumberOrNull(v: unknown): number | null {
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  if (typeof v === 'string' && v.trim() !== '' && Number.isFinite(Number(v))) return Number(v);
  return null;
}
function normalizeRow(raw: unknown): Row | null {
  if (!raw || typeof raw !== 'object') return null;
  const r = raw as Record<string, unknown>;
  const id = asString(r.id);
  if (!id) return null;
  return {
    id,
    customer_id: asString(r.customer_id),
    op_type: asString(r.op_type),
    currency_code: asString(r.currency_code),
    budget_min: asNumberOrNull(r.budget_min),
    budget_max: asNumberOrNull(r.budget_max),
    min_gross_sqm: asNumberOrNull(r.min_gross_sqm),
    max_gross_sqm: asNumberOrNull(r.max_gross_sqm),
    visibility: asString(r.visibility),
    status_term_id: asString(r.status_term_id),
    created_at: asString(r.created_at),
    updated_at: asString(r.updated_at),
  };
}

function fmtMoney(n: number | null, currency: string): string {
  if (n == null) return '—';
  return `${new Intl.NumberFormat('tr-TR').format(n)} ${currency}`;
}
function fmtRange(a: number | null, b: number | null): string {
  if (a == null && b == null) return '—';
  return `${a ?? '…'} – ${b ?? '…'}`;
}

export function CustomerRequestsList() {
  const ws = useCurrentWorkspace();
  const workspaceId = ws.data?.workspace_id;

  const listFn = useServerFn(listDefaultCustomerRequests);
  const q = useQuery({
    queryKey: ['customer-requests', workspaceId],
    enabled: !!workspaceId,
    queryFn: async () => {
      const result = await listFn({ data: { workspace_id: workspaceId! } });
      if (isGate4aApiError(result)) {
        throw new Error(mapGate4aApiErrorCode(result.error.code));
      }
      const rows = Array.isArray(result.rows) ? result.rows : [];
      return rows.map(normalizeRow).filter((r): r is Row => r !== null);
    },
  });

  // status term_id -> slug map for display + change-status action
  const statusMap = useQuery({
    queryKey: ['cr-status-vocab'],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('vocabulary_terms')
        .select('id, slug')
        .eq('category', 'customer_request_status');
      if (error) throw error;
      const byId = new Map<string, string>();
      const bySlug = new Map<string, string>();
      for (const row of (data ?? []) as Array<{ id: string; slug: string }>) {
        byId.set(row.id, row.slug);
        bySlug.set(row.slug, row.id);
      }
      return { byId, bySlug };
    },
  });

  const customerMap = useQuery({
    queryKey: ['cr-customers-display', workspaceId],
    enabled: !!workspaceId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('customers')
        .select('id, contacts(display_name)')
        .eq('workspace_id', workspaceId!)
        .limit(500);
      if (error) throw error;
      type Raw = { id: string; contacts: { display_name: string } | null };
      const map = new Map<string, string>();
      for (const r of (data ?? []) as unknown as Raw[]) {
        map.set(r.id, r.contacts?.display_name ?? '—');
      }
      return map;
    },
  });

  const qc = useQueryClient();
  const statusFn = useServerFn(setCustomerRequestStatus);
  const visFn = useServerFn(setCustomerRequestVisibility);
  const invalidate = () =>
    qc.invalidateQueries({ queryKey: ['customer-requests', workspaceId] });

  const statusMut = useMutation({
    mutationFn: (data: CustomerRequestSetStatusInput) => statusFn({ data }),
    onSuccess: (r) => {
      if (isGate4aApiError(r)) {
        toast.error(mapGate4aApiErrorCode(r.error.code));
        return;
      }
      toast.success(t('common.success'));
      invalidate();
    },
    onError: () => toast.error(mapGate4aApiErrorCode('gate4a.internal_error')),
  });
  const visMut = useMutation({
    mutationFn: (data: CustomerRequestSetVisibilityInput) => visFn({ data }),
    onSuccess: (r) => {
      if (isGate4aApiError(r)) {
        toast.error(mapGate4aApiErrorCode(r.error.code));
        return;
      }
      toast.success(t('common.success'));
      invalidate();
    },
    onError: () => toast.error(mapGate4aApiErrorCode('gate4a.internal_error')),
  });

  const rows = useMemo(() => q.data ?? [], [q.data]);

  if (ws.isLoading) return <div className="text-muted-foreground">{t('common.loading')}</div>;
  if (!workspaceId) return <div className="text-muted-foreground">{t('error.NO_WORKSPACE')}</div>;

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">{t('cr.title')}</h1>
        <CustomerRequestCreateDialog workspaceId={workspaceId} />
      </div>

      <div className="rounded-md border border-border">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t('cr.customer')}</TableHead>
              <TableHead>{t('cr.op_type')}</TableHead>
              <TableHead>{t('cr.budget')}</TableHead>
              <TableHead>{t('cr.sqm')}</TableHead>
              <TableHead>{t('cr.status')}</TableHead>
              <TableHead>{t('cr.visibility')}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {q.isLoading ? (
              <TableRow>
                <TableCell colSpan={6} className="text-center text-muted-foreground">
                  {t('common.loading')}
                </TableCell>
              </TableRow>
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={6} className="text-center text-muted-foreground">
                  {t('cr.empty')}
                </TableCell>
              </TableRow>
            ) : (
              rows.map((r) => {
                const slug = statusMap.data?.byId.get(r.status_term_id) ?? '';
                const isKnownStatus = StatusSlug.options.includes(
                  slug as (typeof StatusSlug.options)[number],
                );
                const opLabel =
                  r.op_type === 'sale' || r.op_type === 'rent'
                    ? t(`cr.op_type.${r.op_type}` as CrmKey)
                    : r.op_type || '—';
                return (
                  <TableRow key={r.id}>
                    <TableCell>{customerMap.data?.get(r.customer_id) ?? '—'}</TableCell>
                    <TableCell>
                      <Badge variant="outline">{opLabel}</Badge>
                    </TableCell>
                    <TableCell className="text-muted-foreground">
                      {r.budget_max != null || r.budget_min != null
                        ? `${fmtMoney(r.budget_max, r.currency_code)}${
                            r.budget_min != null
                              ? ` · min ${fmtMoney(r.budget_min, r.currency_code)}`
                              : ''
                          }`
                        : '—'}
                    </TableCell>
                    <TableCell className="text-muted-foreground">
                      {fmtRange(r.min_gross_sqm, r.max_gross_sqm)}
                    </TableCell>
                    <TableCell>
                      <Select
                        value={isKnownStatus ? slug : ''}
                        onValueChange={(v) =>
                          statusMut.mutate({
                            request_id: r.id,
                            status_slug: v as (typeof StatusSlug.options)[number],
                          })
                        }
                      >
                        <SelectTrigger className="w-36" aria-label={t('cr.change_status')}>
                          <SelectValue placeholder="—" />
                        </SelectTrigger>
                        <SelectContent>
                          {StatusSlug.options.map((s) => (
                            <SelectItem key={s} value={s}>
                              {t(`cr.status.${s}` as CrmKey)}
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                    </TableCell>
                    <TableCell>
                      <Select
                        value={
                          r.visibility === 'private' || r.visibility === 'workspace'
                            ? r.visibility
                            : ''
                        }
                        onValueChange={(v) =>
                          visMut.mutate({
                            request_id: r.id,
                            visibility: v as (typeof Visibility.options)[number],
                          })
                        }
                      >
                        <SelectTrigger className="w-40" aria-label={t('cr.change_visibility')}>
                          <SelectValue placeholder="—" />
                        </SelectTrigger>
                        <SelectContent>
                          {Visibility.options.map((v) => (
                            <SelectItem key={v} value={v}>
                              {t(`cr.visibility.${v}` as CrmKey)}
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                    </TableCell>
                  </TableRow>
                );
              })
            )}
          </TableBody>
        </Table>
      </div>
    </div>
  );
}

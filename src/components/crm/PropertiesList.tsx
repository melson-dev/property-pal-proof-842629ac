// Gate 4B — Minimal Portföyler list.
// Calls server fns only; no direct DML on public.properties.

import { useMemo, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { toast } from 'sonner';
import { supabase } from '@/integrations/supabase/client';
import {
  listDefaultProperties,
  setPropertyStatus,
  trashProperty,
} from '@/lib/properties.functions';
import {
  PropertyStatusSlug,
  type PropertySetStatusInput,
  type PropertyTrashInput,
} from '@/lib/properties.schemas';
import { isGate4bApiError, mapGate4bApiErrorCode } from '@/lib/gate4b-ui-errors';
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
import { Button } from '@/components/ui/button';
import { t, type CrmKey } from '@/lib/i18n/crm';
import { PropertyCreateDialog } from './PropertyCreateDialog';
import { PropertyEditDialog } from './PropertyEditDialog';
import { PropertyTrashAction } from './PropertyTrashAction';

export type PropertyRow = {
  id: string;
  workspace_id: string;
  owner_user_id: string;
  owner_contact_id: string | null;
  title: string;
  op_type: string;
  currency_code: string;
  price: number | null;
  gross_sqm: number | null;
  net_sqm: number | null;
  floor: number | null;
  floor_label: string | null;
  total_floors: number | null;
  status_term_id: string;
  visibility: string;
  created_at: string;
  updated_at: string;
};

function asString(v: unknown): string {
  return typeof v === 'string' ? v : '';
}
function asNumberOrNull(v: unknown): number | null {
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  if (typeof v === 'string' && v.trim() !== '' && Number.isFinite(Number(v)))
    return Number(v);
  return null;
}
function asStringOrNull(v: unknown): string | null {
  return typeof v === 'string' && v !== '' ? v : null;
}
function normalizeRow(raw: unknown): PropertyRow | null {
  if (!raw || typeof raw !== 'object') return null;
  const r = raw as Record<string, unknown>;
  const id = asString(r.id);
  if (!id) return null;
  return {
    id,
    workspace_id: asString(r.workspace_id),
    owner_user_id: asString(r.owner_user_id),
    owner_contact_id: asStringOrNull(r.owner_contact_id),
    title: asString(r.title),
    op_type: asString(r.op_type),
    currency_code: asString(r.currency_code),
    price: asNumberOrNull(r.price),
    gross_sqm: asNumberOrNull(r.gross_sqm),
    net_sqm: asNumberOrNull(r.net_sqm),
    floor: asNumberOrNull(r.floor),
    floor_label: asStringOrNull(r.floor_label),
    total_floors: asNumberOrNull(r.total_floors),
    status_term_id: asString(r.status_term_id),
    visibility: asString(r.visibility),
    created_at: asString(r.created_at),
    updated_at: asString(r.updated_at),
  };
}

function fmtMoney(n: number | null, currency: string): string {
  if (n == null) return '—';
  return `${new Intl.NumberFormat('tr-TR').format(n)} ${currency}`;
}
function fmtSqm(g: number | null, n: number | null): string {
  if (g == null && n == null) return '—';
  return `${g ?? '…'} / ${n ?? '…'}`;
}
function fmtFloor(row: PropertyRow): string {
  if (row.floor_label) return row.floor_label;
  if (row.floor == null && row.total_floors == null) return '—';
  return `${row.floor ?? '…'}/${row.total_floors ?? '…'}`;
}
function fmtDate(iso: string): string {
  if (!iso) return '—';
  try {
    return new Intl.DateTimeFormat('tr-TR', {
      dateStyle: 'short',
    }).format(new Date(iso));
  } catch {
    return iso;
  }
}

export function PropertiesList() {
  const ws = useCurrentWorkspace();
  const workspaceId = ws.data?.workspace_id;

  const listFn = useServerFn(listDefaultProperties);
  const q = useQuery({
    queryKey: ['properties', workspaceId],
    enabled: !!workspaceId,
    queryFn: async () => {
      const result = await listFn({ data: { workspace_id: workspaceId! } });
      if (isGate4bApiError(result)) {
        throw new Error(mapGate4bApiErrorCode(result.error.code));
      }
      const rows = Array.isArray(result.rows) ? result.rows : [];
      return rows
        .map(normalizeRow)
        .filter((r): r is PropertyRow => r !== null);
    },
  });

  // status term_id -> slug map for display + change-status action
  const statusMap = useQuery({
    queryKey: ['prop-status-vocab'],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('vocabulary_terms')
        .select('id, slug')
        .eq('category', 'property_status');
      if (error) throw error;
      const byId = new Map<string, string>();
      for (const row of (data ?? []) as Array<{ id: string; slug: string }>) {
        byId.set(row.id, row.slug);
      }
      return { byId };
    },
  });

  const qc = useQueryClient();
  const statusFn = useServerFn(setPropertyStatus);
  const trashFn = useServerFn(trashProperty);
  const invalidate = () =>
    qc.invalidateQueries({ queryKey: ['properties', workspaceId] });

  const statusMut = useMutation({
    mutationFn: (data: PropertySetStatusInput) => statusFn({ data }),
    onSuccess: (r) => {
      if (isGate4bApiError(r)) {
        toast.error(mapGate4bApiErrorCode(r.error.code));
        return;
      }
      toast.success(t('common.success'));
      invalidate();
    },
    onError: () => toast.error(mapGate4bApiErrorCode('gate4b.internal_error')),
  });

  const trashMut = useMutation({
    mutationFn: (data: PropertyTrashInput) => trashFn({ data }),
    onSuccess: (r) => {
      if (isGate4bApiError(r)) {
        toast.error(mapGate4bApiErrorCode(r.error.code));
        return;
      }
      toast.success(t('common.success'));
      invalidate();
    },
    onError: () => toast.error(mapGate4bApiErrorCode('gate4b.internal_error')),
  });

  const [editing, setEditing] = useState<PropertyRow | null>(null);

  const rows = useMemo(() => q.data ?? [], [q.data]);

  if (ws.isLoading)
    return <div className="text-muted-foreground">{t('common.loading')}</div>;
  if (!workspaceId)
    return <div className="text-muted-foreground">{t('error.NO_WORKSPACE')}</div>;

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">{t('prop.title')}</h1>
        <PropertyCreateDialog workspaceId={workspaceId} />
      </div>

      <div className="rounded-md border border-border">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t('prop.field.title')}</TableHead>
              <TableHead>{t('prop.field.op_type')}</TableHead>
              <TableHead>{t('prop.field.status')}</TableHead>
              <TableHead>{t('prop.field.price')}</TableHead>
              <TableHead>{t('prop.field.sqm')}</TableHead>
              <TableHead>{t('prop.field.floor')}</TableHead>
              <TableHead>{t('prop.field.updated')}</TableHead>
              <TableHead className="text-right">{t('common.actions')}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {q.isLoading ? (
              <TableRow>
                <TableCell
                  colSpan={8}
                  className="text-center text-muted-foreground"
                >
                  {t('common.loading')}
                </TableCell>
              </TableRow>
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell
                  colSpan={8}
                  className="text-center text-muted-foreground"
                >
                  {t('prop.empty')}
                </TableCell>
              </TableRow>
            ) : (
              rows.map((r) => {
                const slug = statusMap.data?.byId.get(r.status_term_id) ?? '';
                const isKnownStatus = PropertyStatusSlug.options.includes(
                  slug as (typeof PropertyStatusSlug.options)[number],
                );
                const opLabel =
                  r.op_type === 'sale' || r.op_type === 'rent'
                    ? t(`prop.op_type.${r.op_type}` as CrmKey)
                    : r.op_type || '—';
                return (
                  <TableRow key={r.id}>
                    <TableCell className="font-medium">
                      {r.title || '—'}
                    </TableCell>
                    <TableCell>
                      <Badge variant="outline">{opLabel}</Badge>
                    </TableCell>
                    <TableCell>
                      <Select
                        value={isKnownStatus ? slug : ''}
                        onValueChange={(v) =>
                          statusMut.mutate({
                            property_id: r.id,
                            status_slug:
                              v as (typeof PropertyStatusSlug.options)[number],
                          })
                        }
                      >
                        <SelectTrigger
                          className="w-32"
                          aria-label={t('prop.change_status')}
                        >
                          <SelectValue placeholder="—" />
                        </SelectTrigger>
                        <SelectContent>
                          {PropertyStatusSlug.options.map((s) => (
                            <SelectItem key={s} value={s}>
                              {t(`prop.status.${s}` as CrmKey)}
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                    </TableCell>
                    <TableCell className="text-muted-foreground">
                      {fmtMoney(r.price, r.currency_code)}
                    </TableCell>
                    <TableCell className="text-muted-foreground">
                      {fmtSqm(r.gross_sqm, r.net_sqm)}
                    </TableCell>
                    <TableCell className="text-muted-foreground">
                      {fmtFloor(r)}
                    </TableCell>
                    <TableCell className="text-muted-foreground">
                      {fmtDate(r.updated_at)}
                    </TableCell>
                    <TableCell className="text-right">
                      <div className="flex justify-end gap-2">
                        <Button
                          variant="outline"
                          size="sm"
                          onClick={() => setEditing(r)}
                        >
                          {t('common.edit')}
                        </Button>
                        <PropertyTrashAction
                          propertyId={r.id}
                          pending={trashMut.isPending}
                          onConfirm={(reason) =>
                            trashMut.mutate({ property_id: r.id, reason })
                          }
                        />
                      </div>
                    </TableCell>
                  </TableRow>
                );
              })
            )}
          </TableBody>
        </Table>
      </div>

      {editing && (
        <PropertyEditDialog
          row={editing}
          open={!!editing}
          onOpenChange={(v) => !v && setEditing(null)}
          onSaved={() => {
            setEditing(null);
            invalidate();
          }}
        />
      )}
    </div>
  );
}

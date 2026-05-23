// Gate 4A — Minimal "Talep Oluştur" dialog.
// Fields: customer, op_type, currency, budgets, gross sqm, status.
// Advanced criteria (areas, features, vocab) intentionally NOT included.

import { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { toast } from 'sonner';
import { createCustomerRequest } from '@/lib/customer-requests.functions';
import {
  CurrencyCode,
  OpType,
  StatusSlug,
  type CustomerRequestCreateInput,
} from '@/lib/customer-requests.schemas';
import { isGate4aApiError, mapGate4aApiErrorCode } from '@/lib/gate4a-ui-errors';
import { supabase } from '@/integrations/supabase/client';
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from '@/components/ui/dialog';
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { t } from '@/lib/i18n/crm';

type Props = { workspaceId: string };

type CustomerOption = { id: string; display_name: string };

function num(v: string): number | undefined {
  const s = v.trim();
  if (!s) return undefined;
  const n = Number(s);
  return Number.isFinite(n) ? n : undefined;
}
function intOrUndef(v: string): number | undefined {
  const n = num(v);
  return n === undefined ? undefined : Math.trunc(n);
}

export function CustomerRequestCreateDialog({ workspaceId }: Props) {
  const [open, setOpen] = useState(false);
  const [customerId, setCustomerId] = useState<string>('');
  const [opType, setOpType] = useState<'sale' | 'rent'>('sale');
  const [currency, setCurrency] = useState<'TRY' | 'USD' | 'EUR' | 'GBP'>('TRY');
  const [budgetMin, setBudgetMin] = useState('');
  const [budgetMax, setBudgetMax] = useState('');
  const [minSqm, setMinSqm] = useState('');
  const [maxSqm, setMaxSqm] = useState('');
  const [status, setStatus] = useState<'open' | 'paused' | 'fulfilled' | 'cancelled'>('open');
  const [budgetError, setBudgetError] = useState<string | null>(null);
  const [sqmError, setSqmError] = useState<string | null>(null);

  const BUDGET_ERR = 'Minimum bütçe, maksimum bütçeden yüksek olamaz.';
  const SQM_ERR = 'Minimum m², maksimum m²\u2019den yüksek olamaz.';

  const customers = useQuery<CustomerOption[]>({
    queryKey: ['cr-customer-select', workspaceId],
    enabled: open && !!workspaceId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('customers')
        .select('id, contacts(display_name)')
        .eq('workspace_id', workspaceId)
        .is('deleted_at', null)
        .order('created_at', { ascending: false })
        .limit(200);
      if (error) throw error;
      type Raw = { id: string; contacts: { display_name: string } | null };
      return ((data ?? []) as unknown as Raw[]).map((r) => ({
        id: r.id,
        display_name: r.contacts?.display_name ?? '—',
      }));
    },
  });

  const qc = useQueryClient();
  const fn = useServerFn(createCustomerRequest);
  const m = useMutation({
    mutationFn: (data: CustomerRequestCreateInput) => fn({ data }),
    onSuccess: (result) => {
      if (isGate4aApiError(result)) {
        toast.error(mapGate4aApiErrorCode(result.error.code));
        return;
      }
      toast.success(t('common.success'));
      qc.invalidateQueries({ queryKey: ['customer-requests', workspaceId] });
      setOpen(false);
      // reset minimal
      setCustomerId('');
      setBudgetMin('');
      setBudgetMax('');
      setMinSqm('');
      setMaxSqm('');
      setBudgetError(null);
      setSqmError(null);
    },
    onError: () => toast.error(mapGate4aApiErrorCode('gate4a.internal_error')),
  });

  const canSubmit = !!customerId && !m.isPending;

  const onSubmit = () => {
    if (!customerId) return;
    const bMin = num(budgetMin);
    const bMax = num(budgetMax);
    const sMin = intOrUndef(minSqm);
    const sMax = intOrUndef(maxSqm);
    let ok = true;
    if (bMin !== undefined && bMax !== undefined && bMin > bMax) {
      setBudgetError(BUDGET_ERR);
      ok = false;
    } else {
      setBudgetError(null);
    }
    if (sMin !== undefined && sMax !== undefined && sMin > sMax) {
      setSqmError(SQM_ERR);
      ok = false;
    } else {
      setSqmError(null);
    }
    if (!ok) return;
    try {
      m.mutate({
        customer_id: customerId,
        op_type: opType,
        currency_code: currency,
        visibility: 'private' as const,
        status_slug: status,
        budget_min: bMin,
        budget_max: bMax,
        min_gross_sqm: sMin,
        max_gross_sqm: sMax,
      });
    } catch {
      toast.error(mapGate4aApiErrorCode('gate4a.internal_error'));
    }
  };

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm">{t('cr.new')}</Button>
      </DialogTrigger>
      <DialogContent className="max-w-lg">
        <DialogHeader>
          <DialogTitle>{t('cr.new')}</DialogTitle>
        </DialogHeader>
        <div className="space-y-3">
          <div className="space-y-1">
            <Label>{t('cr.customer')}</Label>
            <Select value={customerId} onValueChange={setCustomerId}>
              <SelectTrigger>
                <SelectValue placeholder={t('cr.customer.placeholder')} />
              </SelectTrigger>
              <SelectContent>
                {(customers.data ?? []).map((c) => (
                  <SelectItem key={c.id} value={c.id}>
                    {c.display_name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1">
              <Label>{t('cr.op_type')}</Label>
              <Select value={opType} onValueChange={(v) => setOpType(v as typeof opType)}>
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {OpType.options.map((o) => (
                    <SelectItem key={o} value={o}>
                      {t(`cr.op_type.${o}` as 'cr.op_type.sale')}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1">
              <Label>{t('cr.currency')}</Label>
              <Select
                value={currency}
                onValueChange={(v) => setCurrency(v as typeof currency)}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {CurrencyCode.options.map((c) => (
                    <SelectItem key={c} value={c}>
                      {c}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          </div>

          <div className="space-y-1">
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label>{t('cr.budget_max')}</Label>
                <Input
                  inputMode="decimal"
                  value={budgetMax}
                  onChange={(e) => {
                    setBudgetMax(e.target.value);
                    if (budgetError) setBudgetError(null);
                  }}
                  aria-invalid={!!budgetError}
                />
              </div>
              <div className="space-y-1">
                <Label>{t('cr.budget_min')}</Label>
                <Input
                  inputMode="decimal"
                  value={budgetMin}
                  onChange={(e) => {
                    setBudgetMin(e.target.value);
                    if (budgetError) setBudgetError(null);
                  }}
                  aria-invalid={!!budgetError}
                />
              </div>
            </div>
            {budgetError && (
              <p className="text-sm text-destructive">{budgetError}</p>
            )}
          </div>

          <div className="space-y-1">
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label>{t('cr.min_sqm')}</Label>
                <Input
                  inputMode="numeric"
                  value={minSqm}
                  onChange={(e) => {
                    setMinSqm(e.target.value);
                    if (sqmError) setSqmError(null);
                  }}
                  aria-invalid={!!sqmError}
                />
              </div>
              <div className="space-y-1">
                <Label>{t('cr.max_sqm')}</Label>
                <Input
                  inputMode="numeric"
                  value={maxSqm}
                  onChange={(e) => {
                    setMaxSqm(e.target.value);
                    if (sqmError) setSqmError(null);
                  }}
                  aria-invalid={!!sqmError}
                />
              </div>
            </div>
            {sqmError && <p className="text-sm text-destructive">{sqmError}</p>}
          </div>

          <div className="space-y-1">
            <Label>{t('cr.status')}</Label>
            <Select value={status} onValueChange={(v) => setStatus(v as typeof status)}>
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {StatusSlug.options.map((s) => (
                  <SelectItem key={s} value={s}>
                    {t(`cr.status.${s}` as 'cr.status.open')}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        </div>

        <DialogFooter>
          <Button variant="ghost" onClick={() => setOpen(false)}>
            {t('common.cancel')}
          </Button>
          <Button onClick={onSubmit} disabled={!canSubmit}>
            {t('common.create')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

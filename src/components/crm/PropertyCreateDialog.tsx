// Gate 4B — Minimal "Yeni Portföy" create dialog.
// Visibility is never shown; always sent as 'private'.
// owner_contact_id is omitted (deferred to a future contact picker).

import { useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { toast } from 'sonner';
import { createProperty } from '@/lib/properties.functions';
import {
  CurrencyCode,
  OpType,
  type PropertyCreateInput,
} from '@/lib/properties.schemas';
import { isGate4bApiError, mapGate4bApiErrorCode } from '@/lib/gate4b-ui-errors';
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

export function PropertyCreateDialog({ workspaceId }: Props) {
  const [open, setOpen] = useState(false);
  const [title, setTitle] = useState('');
  const [opType, setOpType] = useState<'sale' | 'rent'>('sale');
  const [currency, setCurrency] = useState<'TRY' | 'USD' | 'EUR' | 'GBP'>('TRY');
  const [price, setPrice] = useState('');
  const [grossSqm, setGrossSqm] = useState('');
  const [netSqm, setNetSqm] = useState('');
  const [floor, setFloor] = useState('');
  const [floorLabel, setFloorLabel] = useState('');
  const [totalFloors, setTotalFloors] = useState('');
  const [sqmError, setSqmError] = useState<string | null>(null);
  const [floorError, setFloorError] = useState<string | null>(null);

  const reset = () => {
    setTitle('');
    setOpType('sale');
    setCurrency('TRY');
    setPrice('');
    setGrossSqm('');
    setNetSqm('');
    setFloor('');
    setFloorLabel('');
    setTotalFloors('');
    setSqmError(null);
    setFloorError(null);
  };

  const qc = useQueryClient();
  const fn = useServerFn(createProperty);
  const m = useMutation({
    mutationFn: (data: PropertyCreateInput) => fn({ data }),
    onSuccess: (result) => {
      if (isGate4bApiError(result)) {
        toast.error(mapGate4bApiErrorCode(result.error.code));
        return;
      }
      toast.success(t('common.success'));
      qc.invalidateQueries({ queryKey: ['properties', workspaceId] });
      setOpen(false);
      reset();
    },
    onError: () => toast.error(mapGate4bApiErrorCode('gate4b.internal_error')),
  });

  const canSubmit = !!title.trim() && !m.isPending;

  const onSubmit = () => {
    const trimmed = title.trim();
    if (!trimmed) return;
    const p = num(price);
    const g = num(grossSqm);
    const n = num(netSqm);
    const f = intOrUndef(floor);
    const tf = intOrUndef(totalFloors);

    let ok = true;
    if (g !== undefined && n !== undefined && n > g) {
      setSqmError(mapGate4bApiErrorCode('gate4b.net_gt_gross'));
      ok = false;
    } else {
      setSqmError(null);
    }
    if (f !== undefined && tf !== undefined && f > tf) {
      setFloorError(mapGate4bApiErrorCode('gate4b.floor_gt_total'));
      ok = false;
    } else {
      setFloorError(null);
    }
    if (!ok) return;

    m.mutate({
      workspace_id: workspaceId,
      title: trimmed,
      op_type: opType,
      currency_code: currency,
      visibility: 'private' as const,
      price: p,
      gross_sqm: g,
      net_sqm: n,
      floor: f,
      floor_label: floorLabel.trim() ? floorLabel.trim() : undefined,
      total_floors: tf,
    });
  };

  return (
    <Dialog
      open={open}
      onOpenChange={(v) => {
        setOpen(v);
        if (!v) reset();
      }}
    >
      <DialogTrigger asChild>
        <Button size="sm">{t('prop.action.new')}</Button>
      </DialogTrigger>
      <DialogContent className="max-w-lg">
        <DialogHeader>
          <DialogTitle>{t('prop.action.new')}</DialogTitle>
        </DialogHeader>
        <div className="space-y-3">
          <div className="space-y-1">
            <Label>{t('prop.field.title')}</Label>
            <Input value={title} onChange={(e) => setTitle(e.target.value)} />
          </div>

          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1">
              <Label>{t('prop.field.op_type')}</Label>
              <Select
                value={opType}
                onValueChange={(v) => setOpType(v as typeof opType)}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {OpType.options.map((o) => (
                    <SelectItem key={o} value={o}>
                      {t(`prop.op_type.${o}` as 'prop.op_type.sale')}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1">
              <Label>{t('prop.field.currency')}</Label>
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
            <Label>{t('prop.field.price')}</Label>
            <Input
              inputMode="decimal"
              value={price}
              onChange={(e) => setPrice(e.target.value)}
            />
          </div>

          <div className="space-y-1">
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label>{t('prop.field.gross_sqm')}</Label>
                <Input
                  inputMode="decimal"
                  value={grossSqm}
                  onChange={(e) => {
                    setGrossSqm(e.target.value);
                    if (sqmError) setSqmError(null);
                  }}
                  aria-invalid={!!sqmError}
                />
              </div>
              <div className="space-y-1">
                <Label>{t('prop.field.net_sqm')}</Label>
                <Input
                  inputMode="decimal"
                  value={netSqm}
                  onChange={(e) => {
                    setNetSqm(e.target.value);
                    if (sqmError) setSqmError(null);
                  }}
                  aria-invalid={!!sqmError}
                />
              </div>
            </div>
            {sqmError && <p className="text-sm text-destructive">{sqmError}</p>}
          </div>

          <div className="space-y-1">
            <div className="grid grid-cols-3 gap-3">
              <div className="space-y-1">
                <Label>{t('prop.field.floor')}</Label>
                <Input
                  inputMode="numeric"
                  value={floor}
                  onChange={(e) => {
                    setFloor(e.target.value);
                    if (floorError) setFloorError(null);
                  }}
                  aria-invalid={!!floorError}
                />
              </div>
              <div className="space-y-1">
                <Label>{t('prop.field.total_floors')}</Label>
                <Input
                  inputMode="numeric"
                  value={totalFloors}
                  onChange={(e) => {
                    setTotalFloors(e.target.value);
                    if (floorError) setFloorError(null);
                  }}
                  aria-invalid={!!floorError}
                />
              </div>
              <div className="space-y-1">
                <Label>{t('prop.field.floor_label')}</Label>
                <Input
                  value={floorLabel}
                  onChange={(e) => setFloorLabel(e.target.value)}
                />
              </div>
            </div>
            {floorError && (
              <p className="text-sm text-destructive">{floorError}</p>
            )}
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

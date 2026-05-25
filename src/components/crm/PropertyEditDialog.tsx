// Gate 4B — Minimal "Portföy Düzenle" edit dialog.
// Uses clear_fields when the user explicitly clears a previously-set
// nullable field. visibility / owner_contact_id are never edited here.

import { useEffect, useState } from 'react';
import { useMutation } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { toast } from 'sonner';
import { updateProperty } from '@/lib/properties.functions';
import {
  CurrencyCode,
  OpType,
  PROPERTY_MUTABLE_FIELDS,
  type PropertyUpdateInput,
} from '@/lib/properties.schemas';
import { isGate4bApiError, mapGate4bApiErrorCode } from '@/lib/gate4b-ui-errors';
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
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
import type { PropertyRow } from './PropertiesList';

type Props = {
  row: PropertyRow;
  open: boolean;
  onOpenChange: (v: boolean) => void;
  onSaved: () => void;
};

function numStr(v: number | null): string {
  return v == null ? '' : String(v);
}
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

type ClearField = (typeof PROPERTY_MUTABLE_FIELDS)[number];

export function PropertyEditDialog({ row, open, onOpenChange, onSaved }: Props) {
  const [title, setTitle] = useState(row.title ?? '');
  const [opType, setOpType] = useState<'sale' | 'rent'>(
    row.op_type === 'rent' ? 'rent' : 'sale',
  );
  const [currency, setCurrency] = useState<'TRY' | 'USD' | 'EUR' | 'GBP'>(
    (row.currency_code as 'TRY' | 'USD' | 'EUR' | 'GBP') || 'TRY',
  );
  const [price, setPrice] = useState(numStr(row.price));
  const [grossSqm, setGrossSqm] = useState(numStr(row.gross_sqm));
  const [netSqm, setNetSqm] = useState(numStr(row.net_sqm));
  const [floor, setFloor] = useState(numStr(row.floor));
  const [floorLabel, setFloorLabel] = useState(row.floor_label ?? '');
  const [totalFloors, setTotalFloors] = useState(numStr(row.total_floors));
  const [sqmError, setSqmError] = useState<string | null>(null);
  const [floorError, setFloorError] = useState<string | null>(null);

  useEffect(() => {
    setTitle(row.title ?? '');
    setOpType(row.op_type === 'rent' ? 'rent' : 'sale');
    setCurrency((row.currency_code as 'TRY' | 'USD' | 'EUR' | 'GBP') || 'TRY');
    setPrice(numStr(row.price));
    setGrossSqm(numStr(row.gross_sqm));
    setNetSqm(numStr(row.net_sqm));
    setFloor(numStr(row.floor));
    setFloorLabel(row.floor_label ?? '');
    setTotalFloors(numStr(row.total_floors));
    setSqmError(null);
    setFloorError(null);
  }, [row]);

  const fn = useServerFn(updateProperty);
  const m = useMutation({
    mutationFn: (data: PropertyUpdateInput) => fn({ data }),
    onSuccess: (result) => {
      if (isGate4bApiError(result)) {
        toast.error(mapGate4bApiErrorCode(result.error.code));
        return;
      }
      toast.success(t('common.success'));
      onSaved();
    },
    onError: () => toast.error(mapGate4bApiErrorCode('gate4b.internal_error')),
  });

  const onSubmit = () => {
    const trimmed = title.trim();
    if (!trimmed) return;
    const p = num(price);
    const g = num(grossSqm);
    const n = num(netSqm);
    const f = intOrUndef(floor);
    const tf = intOrUndef(totalFloors);
    const fl = floorLabel.trim();

    let ok = true;
    // Client preflight: compare effective values (new if set, else current).
    const effGross = g !== undefined ? g : row.gross_sqm;
    const effNet = n !== undefined ? n : row.net_sqm;
    if (effGross != null && effNet != null && effNet > effGross) {
      setSqmError(mapGate4bApiErrorCode('gate4b.net_gt_gross'));
      ok = false;
    } else {
      setSqmError(null);
    }
    const effFloor = f !== undefined ? f : row.floor;
    const effTotal = tf !== undefined ? tf : row.total_floors;
    if (effFloor != null && effTotal != null && effFloor > effTotal) {
      setFloorError(mapGate4bApiErrorCode('gate4b.floor_gt_total'));
      ok = false;
    } else {
      setFloorError(null);
    }
    if (!ok) return;

    const update: PropertyUpdateInput = { property_id: row.id };
    const clearFields: ClearField[] = [];

    if (trimmed !== row.title) update.title = trimmed;
    if (opType !== row.op_type) update.op_type = opType;
    if (currency !== row.currency_code) update.currency_code = currency;

    // Optional numerics: set when provided; clear when emptied and previously set.
    const setOrClear = (
      key: ClearField,
      raw: string,
      parsed: number | undefined,
      prev: number | null,
    ) => {
      if (raw.trim() === '') {
        if (prev != null) clearFields.push(key);
      } else if (parsed !== undefined && parsed !== prev) {
        (update as Record<string, unknown>)[key] = parsed;
      }
    };
    setOrClear('price', price, p, row.price);
    setOrClear('gross_sqm', grossSqm, g, row.gross_sqm);
    setOrClear('net_sqm', netSqm, n, row.net_sqm);
    setOrClear('floor', floor, f, row.floor);
    setOrClear('total_floors', totalFloors, tf, row.total_floors);

    if (fl === '') {
      if (row.floor_label) clearFields.push('floor_label');
    } else if (fl !== row.floor_label) {
      update.floor_label = fl;
    }

    if (clearFields.length > 0) update.clear_fields = clearFields;

    m.mutate(update);
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-lg">
        <DialogHeader>
          <DialogTitle>{t('prop.action.edit')}</DialogTitle>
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
          <Button variant="ghost" onClick={() => onOpenChange(false)}>
            {t('common.cancel')}
          </Button>
          <Button onClick={onSubmit} disabled={m.isPending || !title.trim()}>
            {t('common.save')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

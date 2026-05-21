// Gate 3F — shared trash/restore dialogs.
// Trash dialog requires a non-empty TrashReason before calling the server fn.

import { useState } from 'react';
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
import { Label } from '@/components/ui/label';
import { TrashReason } from '@/lib/gate3.schemas';
import { t } from '@/lib/i18n/crm';

type TrashProps = {
  open: boolean;
  onOpenChange: (v: boolean) => void;
  title: string;
  pending: boolean;
  onConfirm: (reason: TrashReason) => void;
};

const REASONS = TrashReason.options;

export function TrashConfirmDialog({
  open,
  onOpenChange,
  title,
  pending,
  onConfirm,
}: TrashProps) {
  const [reason, setReason] = useState<TrashReason | ''>('');
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{title}</DialogTitle>
        </DialogHeader>
        <div className="space-y-2">
          <Label>{t('common.reason')}</Label>
          <Select value={reason} onValueChange={(v) => setReason(v as TrashReason)}>
            <SelectTrigger>
              <SelectValue placeholder={t('common.choose_reason')} />
            </SelectTrigger>
            <SelectContent>
              {REASONS.map((r) => (
                <SelectItem key={r} value={r}>
                  {r}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            {t('common.cancel')}
          </Button>
          <Button
            variant="destructive"
            disabled={pending || !reason}
            onClick={() => reason && onConfirm(reason)}
          >
            {t('common.trash')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

type RestoreProps = {
  open: boolean;
  onOpenChange: (v: boolean) => void;
  title: string;
  pending: boolean;
  onConfirm: () => void;
};

export function RestoreConfirmDialog({
  open,
  onOpenChange,
  title,
  pending,
  onConfirm,
}: RestoreProps) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{title}</DialogTitle>
        </DialogHeader>
        <DialogFooter>
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            {t('common.cancel')}
          </Button>
          <Button disabled={pending} onClick={onConfirm}>
            {t('common.restore')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

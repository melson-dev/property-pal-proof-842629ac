// Gate 4B — Trash action (with required reason). Restore wiring intentionally
// not surfaced in this slice because default list excludes trashed rows.

import { useState } from 'react';
import { Button } from '@/components/ui/button';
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
import { Label } from '@/components/ui/label';
import { TrashReason } from '@/lib/properties.schemas';
import { t } from '@/lib/i18n/crm';

type Props = {
  propertyId: string;
  pending: boolean;
  onConfirm: (reason: TrashReason) => void;
};

export function PropertyTrashAction({ pending, onConfirm }: Props) {
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState<TrashReason | ''>('');

  return (
    <>
      <Button
        variant="outline"
        size="sm"
        onClick={() => {
          setReason('');
          setOpen(true);
        }}
      >
        {t('common.trash')}
      </Button>
      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{t('prop.trash.confirm')}</DialogTitle>
          </DialogHeader>
          <div className="space-y-2">
            <Label>{t('common.reason')}</Label>
            <Select
              value={reason}
              onValueChange={(v) => setReason(v as TrashReason)}
            >
              <SelectTrigger>
                <SelectValue placeholder={t('common.choose_reason')} />
              </SelectTrigger>
              <SelectContent>
                {TrashReason.options.map((r) => (
                  <SelectItem key={r} value={r}>
                    {t(`prop.trash.reason.${r}` as 'prop.trash.reason.other')}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setOpen(false)}>
              {t('common.cancel')}
            </Button>
            <Button
              variant="destructive"
              disabled={pending || !reason}
              onClick={() => {
                if (reason) {
                  onConfirm(reason);
                  setOpen(false);
                }
              }}
            >
              {t('common.trash')}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}

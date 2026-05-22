// Gate 3F — Customer create from a contact (contact_id pre-bound).

import { useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { customerCreate } from '@/lib/customers.functions';
import {
  CustomerStatus,
  CustomerSource,
  type CustomerCreateInput,
} from '@/lib/gate3.schemas';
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
import { useWorkspaceMembers } from '@/hooks/useWorkspaceMembers';
import { useCurrentWorkspace, isSoloWorkspace } from '@/hooks/useCurrentWorkspace';
import { handleApiResult, toastSuccess, toastUnknownError } from './ErrorToast';
import { t } from '@/lib/i18n/crm';

type Props = { contactId: string; workspaceId: string };

const STATUS = CustomerStatus.options;
const SOURCE = CustomerSource.options;
const UNASSIGNED = '__unassigned__';

export function CustomerCreateFromContactDialog({ contactId, workspaceId }: Props) {
  const [open, setOpen] = useState(false);
  const [status, setStatus] = useState<(typeof STATUS)[number]>('lead_new');
  const [source, setSource] = useState<(typeof SOURCE)[number]>('manual');
  const [channel, setChannel] = useState('');
  const [assignedTo, setAssignedTo] = useState<string>(UNASSIGNED);

  const ws = useCurrentWorkspace();
  const solo = isSoloWorkspace(ws.data);
  const members = useWorkspaceMembers(solo ? undefined : workspaceId);

  const qc = useQueryClient();
  const fn = useServerFn(customerCreate);
  const m = useMutation({
    mutationFn: (data: CustomerCreateInput) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['customers'] });
      qc.invalidateQueries({ queryKey: ['contact', contactId] });
      setOpen(false);
    },
    onError: () => toastUnknownError(),
  });

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm">{t('customer.new_from_contact')}</Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{t('customer.new_from_contact')}</DialogTitle>
        </DialogHeader>
        <div className="space-y-3">
          <div className="space-y-1">
            <Label>{t('customer.status')}</Label>
            <Select value={status} onValueChange={(v) => setStatus(v as typeof status)}>
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {STATUS.map((s) => (
                  <SelectItem key={s} value={s}>
                    {s}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-1">
            <Label>{t('customer.source')}</Label>
            <Select value={source} onValueChange={(v) => setSource(v as typeof source)}>
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {SOURCE.map((s) => (
                  <SelectItem key={s} value={s}>
                    {s}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-1">
            <Label>{t('customer.channel')}</Label>
            <Input value={channel} onChange={(e) => setChannel(e.target.value)} />
          </div>
          {!solo && (
            <div className="space-y-1">
              <Label>{t('customer.assigned_to')}</Label>
              <Select value={assignedTo} onValueChange={setAssignedTo}>
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value={UNASSIGNED}>{t('common.unassigned')}</SelectItem>
                  {(members.data ?? []).map((m) => (
                    <SelectItem key={m.user_id} value={m.user_id}>
                      {m.label}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          )}
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={() => setOpen(false)}>
            {t('common.cancel')}
          </Button>
          <Button
            disabled={m.isPending}
            onClick={() =>
              m.mutate({
                contact_id: contactId,
                status,
                source,
                channel: channel.trim() || undefined,
                assigned_to: assignedTo === UNASSIGNED ? undefined : assignedTo,
              })
            }
          >
            {t('common.create')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

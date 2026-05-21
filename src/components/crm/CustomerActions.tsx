// Gate 3F — Customer status change, assign, trash, restore actions.

import { useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import {
  customerChangeStatus,
  customerAssign,
  customerTrash,
  customerRestore,
} from '@/lib/customers.functions';
import { CustomerStatus, type TrashReason } from '@/lib/gate3.schemas';
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { Button } from '@/components/ui/button';
import { useWorkspaceMembers } from '@/hooks/useWorkspaceMembers';
import { handleApiResult, toastSuccess, toastUnknownError } from './ErrorToast';
import { TrashConfirmDialog, RestoreConfirmDialog } from './TrashDialogs';
import { t } from '@/lib/i18n/crm';

const STATUS = CustomerStatus.options;
const UNASSIGNED = '__unassigned__';

export function CustomerStatusChangeAction({
  customerId,
  current,
}: {
  customerId: string;
  current: string;
}) {
  const qc = useQueryClient();
  const fn = useServerFn(customerChangeStatus);
  const m = useMutation({
    mutationFn: (data: { customer_id: string; to_status: (typeof STATUS)[number] }) =>
      fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['customers'] });
      qc.invalidateQueries({ queryKey: ['customer', customerId] });
    },
    onError: () => toastUnknownError(),
  });
  return (
    <Select
      value={current}
      onValueChange={(v) =>
        m.mutate({ customer_id: customerId, to_status: v as (typeof STATUS)[number] })
      }
    >
      <SelectTrigger className="w-40">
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
  );
}

export function CustomerAssignAction({
  customerId,
  workspaceId,
  current,
}: {
  customerId: string;
  workspaceId: string;
  current: string | null;
}) {
  const members = useWorkspaceMembers(workspaceId);
  const qc = useQueryClient();
  const fn = useServerFn(customerAssign);
  const m = useMutation({
    mutationFn: (data: { customer_id: string; assigned_to: string | null }) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['customers'] });
      qc.invalidateQueries({ queryKey: ['customer', customerId] });
    },
    onError: () => toastUnknownError(),
  });
  return (
    <Select
      value={current ?? UNASSIGNED}
      onValueChange={(v) =>
        m.mutate({ customer_id: customerId, assigned_to: v === UNASSIGNED ? null : v })
      }
    >
      <SelectTrigger className="w-56">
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
  );
}

export function CustomerTrashAction({ customerId }: { customerId: string }) {
  const [open, setOpen] = useState(false);
  const qc = useQueryClient();
  const fn = useServerFn(customerTrash);
  const m = useMutation({
    mutationFn: (data: { customer_id: string; reason: TrashReason }) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['customers'] });
      qc.invalidateQueries({ queryKey: ['customer', customerId] });
      setOpen(false);
    },
    onError: () => toastUnknownError(),
  });
  return (
    <>
      <Button variant="outline" size="sm" onClick={() => setOpen(true)}>
        {t('common.trash')}
      </Button>
      <TrashConfirmDialog
        open={open}
        onOpenChange={setOpen}
        title={t('customer.trash.confirm')}
        pending={m.isPending}
        onConfirm={(reason) => m.mutate({ customer_id: customerId, reason })}
      />
    </>
  );
}

export function CustomerRestoreAction({ customerId }: { customerId: string }) {
  const [open, setOpen] = useState(false);
  const qc = useQueryClient();
  const fn = useServerFn(customerRestore);
  const m = useMutation({
    mutationFn: (data: { customer_id: string }) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['customers'] });
      qc.invalidateQueries({ queryKey: ['customer', customerId] });
      setOpen(false);
    },
    onError: () => toastUnknownError(),
  });
  return (
    <>
      <Button variant="outline" size="sm" onClick={() => setOpen(true)}>
        {t('common.restore')}
      </Button>
      <RestoreConfirmDialog
        open={open}
        onOpenChange={setOpen}
        title={t('customer.restore.confirm')}
        pending={m.isPending}
        onConfirm={() => m.mutate({ customer_id: customerId })}
      />
    </>
  );
}

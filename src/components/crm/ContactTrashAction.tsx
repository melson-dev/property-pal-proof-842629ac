// Gate 3F — Contact trash + restore actions wired to server fns.

import { useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { contactTrash, contactRestore } from '@/lib/contacts.functions';
import type { TrashReason } from '@/lib/gate3.schemas';
import { Button } from '@/components/ui/button';
import { handleApiResult, toastSuccess, toastUnknownError } from './ErrorToast';
import { TrashConfirmDialog, RestoreConfirmDialog } from './TrashDialogs';
import { t } from '@/lib/i18n/crm';

export function ContactTrashAction({ contactId }: { contactId: string }) {
  const [open, setOpen] = useState(false);
  const qc = useQueryClient();
  const fn = useServerFn(contactTrash);
  const m = useMutation({
    mutationFn: (data: { contact_id: string; reason: TrashReason }) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['contacts'] });
      qc.invalidateQueries({ queryKey: ['contact', contactId] });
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
        title={t('contact.trash.confirm')}
        pending={m.isPending}
        onConfirm={(reason) => m.mutate({ contact_id: contactId, reason })}
      />
    </>
  );
}

export function ContactRestoreAction({ contactId }: { contactId: string }) {
  const [open, setOpen] = useState(false);
  const qc = useQueryClient();
  const fn = useServerFn(contactRestore);
  const m = useMutation({
    mutationFn: (data: { contact_id: string }) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['contacts'] });
      qc.invalidateQueries({ queryKey: ['contact', contactId] });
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
        title={t('contact.restore.confirm')}
        pending={m.isPending}
        onConfirm={() => m.mutate({ contact_id: contactId })}
      />
    </>
  );
}

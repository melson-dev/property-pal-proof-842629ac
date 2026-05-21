// Gate 3F — Contact edit dialog. UI does NOT construct changed_fields.

import { useEffect, useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { contactUpdate } from '@/lib/contacts.functions';
import type { ContactUpdateInput } from '@/lib/gate3.schemas';
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { handleApiResult, toastSuccess, toastUnknownError } from './ErrorToast';
import { t } from '@/lib/i18n/crm';

type ContactRow = {
  id: string;
  kind: 'person' | 'company' | string;
  first_name: string | null;
  last_name: string | null;
  company_name: string | null;
  primary_email: string | null;
  primary_phone_raw: string | null;
};

type Props = {
  contact: ContactRow;
  open: boolean;
  onOpenChange: (v: boolean) => void;
};

export function ContactEditDialog({ contact, open, onOpenChange }: Props) {
  const [firstName, setFirstName] = useState(contact.first_name ?? '');
  const [lastName, setLastName] = useState(contact.last_name ?? '');
  const [companyName, setCompanyName] = useState(contact.company_name ?? '');
  const [email, setEmail] = useState(contact.primary_email ?? '');
  const [phone, setPhone] = useState(contact.primary_phone_raw ?? '');

  useEffect(() => {
    setFirstName(contact.first_name ?? '');
    setLastName(contact.last_name ?? '');
    setCompanyName(contact.company_name ?? '');
    setEmail(contact.primary_email ?? '');
    setPhone(contact.primary_phone_raw ?? '');
  }, [contact]);

  const qc = useQueryClient();
  const fn = useServerFn(contactUpdate);
  const m = useMutation({
    mutationFn: (data: ContactUpdateInput) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['contacts'] });
      qc.invalidateQueries({ queryKey: ['contact', contact.id] });
      onOpenChange(false);
    },
    onError: () => toastUnknownError(),
  });

  // Send only dirty fields; server infers event metadata. UI never touches changed_fields.
  function buildPayload(): ContactUpdateInput {
    const p: ContactUpdateInput = { contact_id: contact.id };
    if (contact.kind === 'person') {
      if ((contact.first_name ?? '') !== firstName)
        p.first_name = firstName.trim() ? firstName.trim() : null;
      if ((contact.last_name ?? '') !== lastName)
        p.last_name = lastName.trim() ? lastName.trim() : null;
    } else {
      if ((contact.company_name ?? '') !== companyName)
        p.company_name = companyName.trim() ? companyName.trim() : null;
    }
    if ((contact.primary_email ?? '') !== email)
      p.primary_email = email.trim() ? email.trim() : null;
    if ((contact.primary_phone_raw ?? '') !== phone)
      p.primary_phone_raw = phone.trim() ? phone.trim() : null;
    return p;
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{t('contact.edit')}</DialogTitle>
        </DialogHeader>
        <div className="space-y-4">
          {contact.kind === 'person' ? (
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label>{t('contact.first_name')}</Label>
                <Input value={firstName} onChange={(e) => setFirstName(e.target.value)} />
              </div>
              <div className="space-y-1">
                <Label>{t('contact.last_name')}</Label>
                <Input value={lastName} onChange={(e) => setLastName(e.target.value)} />
              </div>
            </div>
          ) : (
            <div className="space-y-1">
              <Label>{t('contact.company_name')}</Label>
              <Input value={companyName} onChange={(e) => setCompanyName(e.target.value)} />
            </div>
          )}
          <div className="space-y-1">
            <Label>{t('contact.primary_email')}</Label>
            <Input type="email" value={email} onChange={(e) => setEmail(e.target.value)} />
          </div>
          <div className="space-y-1">
            <Label>{t('contact.primary_phone_raw')}</Label>
            <Input value={phone} onChange={(e) => setPhone(e.target.value)} />
          </div>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            {t('common.cancel')}
          </Button>
          <Button disabled={m.isPending} onClick={() => m.mutate(buildPayload())}>
            {t('common.save')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

// Gate 3F — Contact create dialog.
// Uses contactCreate server fn; no direct DML; UI does NOT set display_name.

import { useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useServerFn } from '@tanstack/react-start';
import { contactCreate } from '@/lib/contacts.functions';
import type { ContactCreateInput } from '@/lib/gate3.schemas';
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from '@/components/ui/dialog';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group';
import { handleApiResult, toastSuccess, toastUnknownError } from './ErrorToast';
import { t } from '@/lib/i18n/crm';

type Props = { workspaceId: string };

export function ContactCreateDialog({ workspaceId }: Props) {
  const [open, setOpen] = useState(false);
  const [kind, setKind] = useState<'person' | 'company'>('person');
  const [firstName, setFirstName] = useState('');
  const [lastName, setLastName] = useState('');
  const [companyName, setCompanyName] = useState('');
  const [email, setEmail] = useState('');
  const [phone, setPhone] = useState('');

  const qc = useQueryClient();
  const fn = useServerFn(contactCreate);
  const m = useMutation({
    mutationFn: (data: Parameters<typeof fn>[0]['data']) => fn({ data }),
    onSuccess: (result) => {
      const ok = handleApiResult(result);
      if (!ok) return;
      toastSuccess();
      qc.invalidateQueries({ queryKey: ['contacts'] });
      setOpen(false);
      setFirstName('');
      setLastName('');
      setCompanyName('');
      setEmail('');
      setPhone('');
      setKind('person');
    },
    onError: () => toastUnknownError(),
  });

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm">{t('contact.new')}</Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{t('contact.new')}</DialogTitle>
        </DialogHeader>
        <div className="space-y-4">
          <div className="space-y-2">
            <Label>{t('contact.kind')}</Label>
            <RadioGroup
              value={kind}
              onValueChange={(v) => setKind(v as 'person' | 'company')}
              className="flex gap-4"
            >
              <div className="flex items-center gap-2">
                <RadioGroupItem value="person" id="kind-person" />
                <Label htmlFor="kind-person">{t('contact.kind.person')}</Label>
              </div>
              <div className="flex items-center gap-2">
                <RadioGroupItem value="company" id="kind-company" />
                <Label htmlFor="kind-company">{t('contact.kind.company')}</Label>
              </div>
            </RadioGroup>
          </div>

          {kind === 'person' ? (
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label htmlFor="fn">{t('contact.first_name')}</Label>
                <Input id="fn" value={firstName} onChange={(e) => setFirstName(e.target.value)} />
              </div>
              <div className="space-y-1">
                <Label htmlFor="ln">{t('contact.last_name')}</Label>
                <Input id="ln" value={lastName} onChange={(e) => setLastName(e.target.value)} />
              </div>
            </div>
          ) : (
            <div className="space-y-1">
              <Label htmlFor="cn">{t('contact.company_name')}</Label>
              <Input id="cn" value={companyName} onChange={(e) => setCompanyName(e.target.value)} />
            </div>
          )}

          <div className="space-y-1">
            <Label htmlFor="em">{t('contact.primary_email')}</Label>
            <Input
              id="em"
              type="email"
              value={email}
              onChange={(e) => setEmail(e.target.value)}
            />
          </div>
          <div className="space-y-1">
            <Label htmlFor="ph">{t('contact.primary_phone_raw')}</Label>
            <Input id="ph" value={phone} onChange={(e) => setPhone(e.target.value)} />
          </div>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={() => setOpen(false)}>
            {t('common.cancel')}
          </Button>
          <Button
            disabled={m.isPending}
            onClick={() =>
              m.mutate({
                workspace_id: workspaceId,
                kind,
                first_name: kind === 'person' ? firstName.trim() || undefined : undefined,
                last_name: kind === 'person' ? lastName.trim() || undefined : undefined,
                company_name: kind === 'company' ? companyName.trim() || undefined : undefined,
                primary_email: email.trim() || undefined,
                primary_phone_raw: phone.trim() || undefined,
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

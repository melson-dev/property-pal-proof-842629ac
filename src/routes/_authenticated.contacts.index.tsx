import { createFileRoute } from '@tanstack/react-router';
import { ContactsList } from '@/components/crm/ContactsList';

export const Route = createFileRoute('/_authenticated/contacts/')({
  component: ContactsList,
});

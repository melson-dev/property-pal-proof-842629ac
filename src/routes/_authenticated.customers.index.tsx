import { createFileRoute } from '@tanstack/react-router';
import { CustomersList } from '@/components/crm/CustomersList';

export const Route = createFileRoute('/_authenticated/customers/')({
  component: CustomersList,
});

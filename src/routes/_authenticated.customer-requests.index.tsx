import { createFileRoute } from '@tanstack/react-router';
import { CustomerRequestsList } from '@/components/crm/CustomerRequestsList';

export const Route = createFileRoute('/_authenticated/customer-requests/')({
  component: CustomerRequestsList,
});

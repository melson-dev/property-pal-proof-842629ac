import { createFileRoute } from '@tanstack/react-router';
import { CustomerDetail } from '@/components/crm/CustomerDetail';

export const Route = createFileRoute('/_authenticated/customers/$customerId')({
  component: Page,
});

function Page() {
  const { customerId } = Route.useParams();
  return <CustomerDetail customerId={customerId} />;
}

import { createFileRoute } from '@tanstack/react-router';
import { ContactDetail } from '@/components/crm/ContactDetail';

export const Route = createFileRoute('/_authenticated/contacts/$contactId')({
  component: Page,
});

function Page() {
  const { contactId } = Route.useParams();
  return <ContactDetail contactId={contactId} />;
}

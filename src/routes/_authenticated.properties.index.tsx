import { createFileRoute } from '@tanstack/react-router';
import { PropertiesList } from '@/components/crm/PropertiesList';

export const Route = createFileRoute('/_authenticated/properties/')({
  component: PropertiesList,
});

import { createFileRoute, Link, Outlet } from '@tanstack/react-router';
import { Toaster } from '@/components/ui/sonner';
import { t } from '@/lib/i18n/crm';

export const Route = createFileRoute('/_authenticated')({
  component: AuthenticatedLayout,
});

function AuthenticatedLayout() {
  return (
    <div className="min-h-screen bg-background text-foreground">
      <header className="border-b border-border">
        <nav className="mx-auto flex max-w-6xl items-center gap-4 px-4 py-3 text-sm">
          <Link
            to="/contacts"
            className="font-medium text-foreground hover:text-primary"
            activeProps={{ className: 'font-medium text-primary' }}
          >
            {t('nav.contacts')}
          </Link>
          <Link
            to="/customers"
            className="font-medium text-foreground hover:text-primary"
            activeProps={{ className: 'font-medium text-primary' }}
          >
            {t('nav.customers')}
          </Link>
        </nav>
      </header>
      <main className="mx-auto max-w-6xl px-4 py-6">
        <Outlet />
      </main>
      <Toaster />
    </div>
  );
}

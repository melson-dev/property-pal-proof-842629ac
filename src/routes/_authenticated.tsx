import { createFileRoute, Link, Outlet, redirect, useNavigate } from '@tanstack/react-router';
import { Toaster } from '@/components/ui/sonner';
import { Button } from '@/components/ui/button';
import { supabase } from '@/integrations/supabase/client';
import { t } from '@/lib/i18n/crm';

export const Route = createFileRoute('/_authenticated')({
  beforeLoad: async ({ location }) => {
    const { data } = await supabase.auth.getSession();
    if (!data.session) {
      throw redirect({
        to: '/login',
        search: { redirect: location.href },
      });
    }
  },
  component: AuthenticatedLayout,
});

function AuthenticatedLayout() {
  const navigate = useNavigate();

  const handleSignOut = async () => {
    await supabase.auth.signOut();
    navigate({ to: '/login' });
  };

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
          <div className="ml-auto">
            <Button variant="ghost" size="sm" onClick={handleSignOut}>
              Sign out
            </Button>
          </div>
        </nav>
      </header>
      <main className="mx-auto max-w-6xl px-4 py-6">
        <Outlet />
      </main>
      <Toaster />
    </div>
  );
}

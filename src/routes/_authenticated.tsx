import { createFileRoute, Link, Outlet, useNavigate } from '@tanstack/react-router';
import { useEffect, useState } from 'react';
import { Toaster } from '@/components/ui/sonner';
import { Button } from '@/components/ui/button';
import { supabase } from '@/integrations/supabase/client';
import { t } from '@/lib/i18n/crm';

export const Route = createFileRoute('/_authenticated')({
  // No SSR beforeLoad guard: Supabase session lives in localStorage and is
  // unavailable during server prerender, which causes a spurious redirect
  // to /login. Real authorization is enforced by RLS + server functions.
  // This layout only provides a client-side UX gate below.
  component: AuthenticatedLayout,
});

type AuthState = 'checking' | 'authed' | 'unauthed';

function AuthenticatedLayout() {
  const navigate = useNavigate();
  const [state, setState] = useState<AuthState>('checking');

  useEffect(() => {
    let active = true;
    void supabase.auth.getSession().then(({ data }) => {
      if (!active) return;
      if (data.session) {
        setState('authed');
      } else {
        setState('unauthed');
        navigate({ to: '/login' });
      }
    });

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange((_event, session) => {
      if (!active) return;
      if (session) {
        setState('authed');
      } else {
        setState('unauthed');
        navigate({ to: '/login' });
      }
    });

    return () => {
      active = false;
      subscription.unsubscribe();
    };
  }, [navigate]);

  const handleSignOut = async () => {
    await supabase.auth.signOut();
    navigate({ to: '/login' });
  };

  if (state !== 'authed') {
    return (
      <div className="min-h-screen bg-background text-foreground flex items-center justify-center">
        <p className="text-sm text-muted-foreground">Loading…</p>
      </div>
    );
  }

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
          <Link
            to="/properties"
            className="font-medium text-foreground hover:text-primary"
            activeProps={{ className: 'font-medium text-primary' }}
          >
            {t('nav.properties')}
          </Link>
          <Link
            to="/customer-requests"
            className="font-medium text-foreground hover:text-primary"
            activeProps={{ className: 'font-medium text-primary' }}
          >
            {t('nav.customer_requests')}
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

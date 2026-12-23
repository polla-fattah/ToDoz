/** The users-admin page at /admin: an email and password, then the People page. */
import { useCallback, useEffect, useState } from 'react';
import { ArrowRight, LogOut } from 'lucide-react';
import { api, onUnauthorized } from '../api';
import { BrandMark } from '../components/Brand';
import { PrefsProvider } from '../state/prefs';
import { ToastProvider } from '../state/toast';
import { PeopleView } from '../views/PeopleView';

interface Admin {
  name: string;
  email: string;
}

export function AdminApp() {
  return (
    <PrefsProvider>
      <ToastProvider>
        <Gate />
      </ToastProvider>
    </PrefsProvider>
  );
}

function Gate() {
  // undefined while the server is being asked whether this browser is already signed in.
  const [admin, setAdmin] = useState<Admin | null | undefined>(undefined);
  const [notice, setNotice] = useState('');

  useEffect(() => {
    let live = true;
    api
      .adminSession()
      .then((a) => live && setAdmin(a))
      .catch(() => live && setAdmin(null));
    return () => {
      live = false;
    };
  }, []);

  useEffect(() => {
    onUnauthorized(() => {
      setAdmin((was) => {
        if (was) setNotice('Your sign-in ended. Sign in again.');
        return null;
      });
    });
    return () => onUnauthorized(null);
  }, []);

  const signOut = useCallback(async () => {
    try {
      await api.adminSignOut();
      setNotice('');
      setAdmin(null);
    } catch (e) {
      // Saying "signed out" while the server still has the session would be worse than staying here.
      window.alert(e instanceof Error ? e.message : 'Could not sign out');
    }
  }, []);

  if (admin === undefined) return null;
  if (!admin) return <SignIn notice={notice} onSignedIn={setAdmin} />;
  return (
    <div className="admin-shell">
      <header className="admin-bar">
        <BrandMark size={32} />
        <strong>Admin</strong>
        <span className="who">{admin.email}</span>
        <button className="btn btn-sm" onClick={signOut}>
          <LogOut size={14} /> Sign out
        </button>
      </header>
      <PeopleView />
    </div>
  );
}

function SignIn({ notice, onSignedIn }: { notice: string; onSignedIn: (admin: Admin) => void }) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [show, setShow] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    setError('');
    try {
      onSignedIn(await api.adminSignIn(email.trim(), password));
    } catch (err) {
      setError(err instanceof Error ? err.message : 'That did not work');
      setBusy(false);
    }
  }

  return (
    <main className="login-wrap">
      <form className="login admin" onSubmit={submit}>
        <div style={{ display: 'flex', justifyContent: 'center', marginBottom: 10 }}>
          <BrandMark size={90} />
        </div>
        <h1>Admin sign in</h1>
        <label htmlFor="email">Email</label>
        <input id="email" name="email" type="email" autoComplete="username" spellCheck={false} required autoFocus value={email} onChange={(e) => setEmail(e.target.value)} />
        <label htmlFor="current-password">Password</label>
        <div className="password">
          <input
            id="current-password"
            name="password"
            type={show ? 'text' : 'password'}
            autoComplete="current-password"
            required
            maxLength={200}
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
          <button type="button" className="btn" onClick={() => setShow(!show)} aria-pressed={show} aria-controls="current-password">
            {show ? 'Hide' : 'Show'}
          </button>
        </div>
        {(error || notice) && (
          <p className="err" role="alert">
            {error || notice}
          </p>
        )}
        <button className="btn btn-primary" type="submit" disabled={busy}>
          {busy ? 'Signing in…' : 'Sign in'} <ArrowRight size={16} />
        </button>
        <small>For the person who runs this server. Forgot the password? Set a new one on the server with the password command.</small>
      </form>
    </main>
  );
}

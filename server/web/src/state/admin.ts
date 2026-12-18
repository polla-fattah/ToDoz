import { useEffect, useState } from 'react';
import { api } from '../api';

/** True when the signed-in person is an admin of this server (so the People page is shown). Asked once. */
export function useIsAdmin(): boolean {
  const [admin, setAdmin] = useState(false);
  useEffect(() => {
    let live = true;
    api
      .adminStatus()
      .then((a) => live && setAdmin(a))
      .catch(() => live && setAdmin(false));
    return () => {
      live = false;
    };
  }, []);
  return admin;
}

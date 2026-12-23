import '@fontsource-variable/inter';
import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { signInByAdminCookie } from '../api';
import '../styles.css';
import { AdminApp } from './AdminApp';

signInByAdminCookie(); // before the first request: this page is signed in by its cookie, not a token

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <AdminApp />
  </StrictMode>,
);

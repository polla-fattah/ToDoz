/** Small helpers for the People page (admin only). */

/**
 * The address a ToDoz app must be given to connect to this server. The web page is served by the server itself,
 * so it is the page's own origin: it follows the server if it moves to another name or port. Empty when the page
 * has no real address (opened from a file, say).
 */
export function serverAddress(origin: string): string {
  if (!/^https?:\/\/[^/]+/i.test(origin)) return '';
  return origin.replace(/\/+$/, '');
}

export interface PersonDevice {
  id: string;
  name: string;
  createdAt: number; // seconds
  lastSeen: number | null; // seconds
  revoked: boolean;
}

export interface PersonBrowser {
  id: string;
  name: string;
  createdAt: number; // seconds
  lastSeen: number | null; // seconds
}

export interface Person {
  id: string;
  name: string;
  createdAt: number;
  isAdmin: boolean;
  devices: PersonDevice[];
  browsers: PersonBrowser[];
  activeTokens: number;
  lastUsedToken: number | null;
  openTasks: number;
  completedTasks: number;
  storageBytes: number;
}

export interface ServerStats {
  people: number;
  openTasks: number;
  completedTasks: number;
  storageBytes: number;
  databaseBytes: number;
  activeDevices: number;
}

/** How long a one-time code lasts; the server accepts only these. */
export const CODE_LIFETIMES = [
  { minutes: 10, label: '10 minutes' },
  { minutes: 60, label: '1 hour' },
  { minutes: 1440, label: '1 day' },
  { minutes: 10080, label: '7 days' },
] as const;

export function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  const units = ['KB', 'MB', 'GB', 'TB'];
  let value = bytes / 1024;
  let i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  return `${value >= 100 ? Math.round(value) : value.toFixed(1)} ${units[i]}`;
}

/** "5 minutes ago", "3 days ago", "never"; [seconds] and [now] are Unix seconds. */
export function lastSeenText(seconds: number | null, now: number): string {
  if (seconds === null) return 'never';
  const d = Math.max(0, now - seconds);
  if (d < 60) return 'just now';
  const unit = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : 's'} ago`;
  if (d < 3600) return unit(Math.floor(d / 60), 'minute');
  if (d < 86400) return unit(Math.floor(d / 3600), 'hour');
  if (d < 86400 * 60) return unit(Math.floor(d / 86400), 'day');
  return unit(Math.floor(d / (86400 * 30)), 'month');
}

/** The most recent sign of life from a person: a device or a browser/token. */
export function lastActive(p: Pick<Person, 'devices' | 'lastUsedToken'>): number | null {
  const times = [...p.devices.filter((d) => !d.revoked).map((d) => d.lastSeen), p.lastUsedToken].filter((t): t is number => t !== null);
  return times.length ? Math.max(...times) : null;
}

/** The delete button stays off until the name is typed exactly (ignoring spaces at the ends). */
export function deleteConfirmed(typed: string, name: string): boolean {
  return typed.trim() === name;
}

export function activeDevices(p: Pick<Person, 'devices'>): PersonDevice[] {
  return p.devices.filter((d) => !d.revoked);
}

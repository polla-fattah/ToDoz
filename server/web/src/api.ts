import type { Person, ServerStats } from './lib/people';
import type { Comment, CompletedItem, Label, Place, Project, QuickPreview, Section, Task, TaskPatch } from './types';

export class ApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

let token = '';
let unauthorizedHandler: (() => void) | null = null;

export function setToken(value: string) {
  token = value;
}

/** Where the admin calls live: under the token by default, or under the /admin page's own cookie. */
let adminBase = '/v1/admin';

/** Called once by the /admin page, which signs in with email and password instead of a token. */
export function signInByAdminCookie() {
  adminBase = '/admin/api';
}

/** The /admin page's calls carry a header of their own, which the server asks for so that no other site can make them. */
const extraHeaders = (path: string): Record<string, string> => (path.startsWith('/admin/api/') ? { 'X-ToDoz-Admin': '1' } : {});

/** Called when the server says the sign-in is no longer good. */
export function onUnauthorized(handler: (() => void) | null) {
  unauthorizedHandler = handler;
}

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  let res: Response;
  try {
    res = await fetch(path, {
      method,
      headers: {
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...extraHeaders(path),
        ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch {
    throw new ApiError('Cannot reach the server. ToDoz for the web needs a connection.', 0);
  }
  // A wrong password is a 401 too, and keeps the server's own words.
  const admin = path.startsWith('/admin/api/');
  if (res.status === 401 && (token || (admin && path !== '/admin/api/login'))) {
    unauthorizedHandler?.();
    throw new ApiError(admin ? 'Your sign-in ended. Sign in again.' : 'Your sign-in ended. Sign in again with a new code.', 401);
  }
  if (res.status === 204) return undefined as T;
  let json: unknown = null;
  try {
    json = await res.json();
  } catch {
    /* no body */
  }
  if (!res.ok) {
    const message = json && typeof json === 'object' && 'message' in json ? String((json as { message: unknown }).message) : `The server answered ${res.status}`;
    throw new ApiError(message, res.status);
  }
  return json as T;
}

const enc = encodeURIComponent;

export const api = {
  // The /admin page's own sign-in.
  adminSignIn: (email: string, password: string) => request<{ name: string; email: string }>('POST', '/admin/api/login', { email, password }),
  adminSession: () => request<{ name: string; email: string }>('GET', '/admin/api/session'),
  adminSignOut: () => request<void>('POST', '/admin/api/logout'),

  /** Swaps a one-time code for a sign-in token. */
  async login(code: string, name: string): Promise<{ token: string; userName: string }> {
    return request('POST', '/web/login', { code, name });
  },
  signOut: () => request<void>('DELETE', '/api/v1/session'),

  // Running the server (admins only; the server refuses everyone else).
  adminStatus: () => request<{ admin: boolean }>('GET', '/v1/admin/status').then((r) => r.admin),
  adminPeople: () => request<{ you: string; people: Person[]; server: ServerStats }>('GET', `${adminBase}/people`),
  adminAddPerson: (name: string) => request<{ person: Person }>('POST', `${adminBase}/people`, { name }).then((r) => r.person),
  adminRename: (id: string, name: string) => request<{ person: Person }>('POST', `${adminBase}/people/${enc(id)}`, { name }).then((r) => r.person),
  adminCode: (id: string, minutes: number) =>
    request<{ code: string; minutes: number; expiresAt: number }>('POST', `${adminBase}/people/${enc(id)}/invite`, { minutes }),
  adminSignOutAll: (id: string) => request<{ devices: number; tokens: number }>('POST', `${adminBase}/people/${enc(id)}/sign-out-all`, {}),
  adminSignOutDevice: (id: string, deviceId: string) => request<void>('DELETE', `${adminBase}/people/${enc(id)}/devices/${enc(deviceId)}`),
  adminSignOutBrowser: (id: string, tokenId: string) => request<void>('DELETE', `${adminBase}/people/${enc(id)}/browsers/${enc(tokenId)}`),
  adminDelete: (id: string, confirm: string) => request<void>('POST', `${adminBase}/people/${enc(id)}/delete`, { confirm }),
  /** The whole database as a file, to keep somewhere safe. */
  async adminBackup(): Promise<{ blob: Blob; filename: string }> {
    let res: Response;
    try {
      const path = `${adminBase}/backup`;
      res = await fetch(path, { headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...extraHeaders(path) } });
    } catch {
      throw new ApiError('Cannot reach the server. ToDoz for the web needs a connection.', 0);
    }
    if (!res.ok) {
      let message = `The server answered ${res.status}`;
      try {
        const json = (await res.json()) as { message?: string };
        if (json.message) message = json.message;
      } catch {
        /* no body */
      }
      throw new ApiError(message, res.status);
    }
    const named = /filename="([^"]+)"/.exec(res.headers.get('content-disposition') ?? '');
    return { blob: await res.blob(), filename: named?.[1] ?? 'todoz-backup.sqlite' };
  },

  projects: () => request<{ projects: Project[] }>('GET', '/api/v1/projects').then((r) => r.projects),
  sections: () => request<{ sections: Section[] }>('GET', '/api/v1/sections').then((r) => r.sections),
  labels: () => request<{ labels: Label[] }>('GET', '/api/v1/labels').then((r) => r.labels),
  tasks: () => request<{ tasks: Task[] }>('GET', '/api/v1/tasks').then((r) => r.tasks),
  /** The later days of repeating tasks between two dates (days up to `today` are left out), for the calendar. */
  occurrences: (from: string, to: string, today: string) =>
    request<{ occurrences: { task_id: string; date: string }[] }>('GET', `/api/v1/tasks/occurrences?from=${from}&to=${to}&today=${today}`).then((r) => r.occurrences),
  completed: (limit = 100) => request<{ items: CompletedItem[] }>('GET', `/api/v1/completed?limit=${limit}`).then((r) => r.items),
  comments: (taskId: string) => request<{ comments: Comment[] }>('GET', `/api/v1/comments?task_id=${enc(taskId)}`).then((r) => r.comments),

  quickAdd: (text: string, opts: { projectId?: string; today: string }) =>
    request<Task>('POST', '/api/v1/quick-add', { text, project_id: opts.projectId, today: opts.today }),
  quickPreview: (text: string, opts: { projectId?: string; today: string }) =>
    request<QuickPreview>('POST', '/api/v1/quick-add/parse', { text, project_id: opts.projectId, today: opts.today }),

  createTask: (body: TaskPatch & { title: string }) => request<Task>('POST', '/api/v1/tasks', body),
  updateTask: (id: string, patch: TaskPatch) => request<Task>('POST', `/api/v1/tasks/${enc(id)}`, patch),
  closeTask: (id: string) => request<Task>('POST', `/api/v1/tasks/${enc(id)}/close`, {}),
  reopenTask: (id: string) => request<Task>('POST', `/api/v1/tasks/${enc(id)}/reopen`, {}),
  deleteTask: (id: string) => request<void>('DELETE', `/api/v1/tasks/${enc(id)}`),
  reorderTasks: (ids: string[]) => request<void>('POST', '/api/v1/tasks/reorder', { ids }),

  createComment: (taskId: string, content: string) => request<Comment>('POST', '/api/v1/comments', { task_id: taskId, content }),
  deleteComment: (id: string) => request<void>('DELETE', `/api/v1/comments/${enc(id)}`),

  places: () => request<{ places: Place[] }>('GET', '/api/v1/places').then((r) => r.places),
  createPlace: (name: string, url: string) => request<Place>('POST', '/api/v1/places', { name, url }),

  createProject: (name: string) => request<Project>('POST', '/api/v1/projects', { name }),
  createSection: (projectId: string, name: string) => request<Section>('POST', '/api/v1/sections', { project_id: projectId, name }),
  renameSection: (id: string, name: string) => request<Section>('POST', `/api/v1/sections/${enc(id)}`, { name }),
  deleteSection: (id: string) => request<void>('DELETE', `/api/v1/sections/${enc(id)}`),
  reorderSections: (ids: string[]) => request<void>('POST', '/api/v1/sections/reorder', { ids }),
};

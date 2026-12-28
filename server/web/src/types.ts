/** What the server's REST API (/api/v1) sends. */

export type Priority = 1 | 2 | 3 | 4;

export interface Due {
  date: string; // YYYY-MM-DD
  time: string | null; // HH:MM
  recurrence: string | null;
}

/** A later day of a repeating task: shown faded on the calendar (the task itself sits on its next date). */
export interface RepeatCopy {
  task: Task;
  day: string;
}

/** A saved place a task can remind at. */
export interface Place {
  id: string;
  name: string;
  lat: number;
  lng: number;
  radius_m: number;
}

export interface PlaceReminder {
  place_id: string;
  name: string;
  trigger: 'enter' | 'exit';
}

export interface Task {
  id: string;
  title: string;
  description: string;
  project_id: string;
  section_id: string | null;
  parent_id: string | null;
  priority: Priority;
  labels: string[];
  due: Due | null;
  deadline: string | null;
  duration_minutes: number | null;
  /** `30m` is minutes before the due time, `14:00` a time on the due day. */
  reminders: string[];
  place_reminders: PlaceReminder[];
  alert_mode: 'notification' | 'alarm';
  /** Whether an alarm also reads the title aloud. */
  speak_title: boolean;
  is_completed: boolean;
  completed_at: string | null;
  created_at: string;
  updated_at: string;
  order: number;
  /** In a shared project: who does it, and who gave it to them. */
  assignee_id: string | null;
  assigned_by: string | null;
}

/** How a project or filter is shown; the same options the apps save. Without a group, sections (a project) or none (a filter). */
export interface ViewOptions {
  layout: 'list' | 'board' | 'calendar';
  group?: 'none' | 'section' | 'date' | 'priority' | 'label' | 'project';
  sort: 'manual' | 'name' | 'date' | 'priority' | 'added';
  showCompleted: boolean;
  showSubtasks: boolean;
  showDetails: boolean;
}

export interface Project {
  id: string;
  name: string;
  color: number | string | null;
  parent_id: string | null;
  is_favorite: boolean;
  is_archived: boolean;
  is_inbox: boolean;
  order: number;
  view_options: ViewOptions | null;
}

/** The fields of a project that can be changed. */
export type ProjectPatch = Partial<Pick<Project, 'name' | 'parent_id' | 'is_favorite' | 'view_options'> & { color: number }>;

export interface Filter {
  id: string;
  name: string;
  query: string;
  color: number | null;
  is_favorite: boolean;
  order: number;
  view_options: ViewOptions | null;
}

export type FilterPatch = Partial<Pick<Filter, 'name' | 'query' | 'is_favorite' | 'view_options'> & { color: number }>;

/** What a filter finds: a list for each part between commas, or which part of it cannot be read. */
export interface FilterResult {
  lists?: { query: string; task_ids: string[] }[];
  error?: { message: string; start: number; end: number };
}

export type Role = 'owner' | 'admin' | 'member' | 'viewer';

export interface Member {
  id: string;
  name: string;
  role: Role;
}

/** A shared project, as this person sees it. */
export interface Share {
  projectId: string;
  ownerId: string;
  myRole: Role;
  members: Member[];
}

export interface Section {
  id: string;
  project_id: string;
  name: string;
  order: number;
  is_archived: boolean;
}

export interface Label {
  id: string;
  name: string;
  color: number | string | null;
  is_favorite: boolean;
}

export interface Comment {
  id: string;
  task_id: string;
  content: string;
  posted_at: string;
  author_id: string | null;
  attachments: Attachment[];
}

/** A file held by a comment; its bytes are fetched by [hash]. */
export interface Attachment {
  id: string;
  file_name: string;
  mime_type: string;
  size_bytes: number;
  hash: string;
}

export interface CompletedItem {
  id: string;
  task_id: string;
  title: string | null;
  project_id: string | null;
  completed_at: string;
  due_date: string | null;
  due_time: string | null;
}

/** The fields of a task that can be changed (the same names the server takes). */
export interface TaskPatch {
  title?: string;
  description?: string;
  priority?: Priority;
  project_id?: string;
  section_id?: string | null;
  parent_id?: string | null;
  due_date?: string | null;
  due_time?: string | null;
  recurrence?: string | null;
  labels?: string[];
  duration_minutes?: number | null;
  deadline?: string | null;
  reminders?: string[];
  place_reminders?: PlaceReminder[];
  alert_mode?: 'notification' | 'alarm';
  speak_title?: boolean;
  assignee_id?: string | null;
}

export interface QuickToken {
  kind: 'date' | 'time' | 'repeat' | 'deadline' | 'reminder' | 'priority' | 'label' | 'project' | 'section' | 'assignee' | 'place';
  start: number;
  end: number;
}

/** What a Quick Add line means (POST /api/v1/quick-add/parse). */
export interface QuickPreview {
  title: string;
  priority: number | null;
  due: Due | null;
  deadline: string | null;
  labels: string[];
  reminders: string[];
  project: { id: string; name: string | null; typed: string | null; known: boolean };
  section: { id: string | null; name: string | null; typed: string; known: boolean } | null;
  assignee: { id: string; name: string } | null;
  repeat_error: string | null;
  tokens: QuickToken[];
}

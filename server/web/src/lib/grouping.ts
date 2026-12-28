/**
 * How a project or filter shows its tasks: the same rules as the apps (packages/taskflow_core/lib/view_options.dart),
 * so a list looks alike wherever it is opened.
 */
import type { Label, Project, Section, Task, TaskPatch, ViewOptions } from '../types';
import { dayLabel, localNow } from './dates';
import { colKey } from './order';

export type Grouping = NonNullable<ViewOptions['group']>;
export type SortBy = ViewOptions['sort'];

export const DEFAULT_VIEW: ViewOptions = { layout: 'list', sort: 'manual', showCompleted: false, showSubtasks: true, showDetails: true };
export const GROUP_NAMES: Record<Grouping, string> = { none: 'None', section: 'Section', date: 'Due date', priority: 'Priority', label: 'Label', project: 'Project' };
export const SORT_NAMES: Record<SortBy, string> = { manual: 'Manual', name: 'Name', date: 'Due date', priority: 'Priority', added: 'Date added' };

/** One place in a group. A task with two labels sits in two groups, so its place there needs a name of its own. */
export interface Item {
  id: string;
  task: Task;
}

export interface Group {
  /** `col:<value>`, or `col:none`: also the name of its column for drag and drop. */
  key: string;
  /** Section id, date (or `overdue`), priority, label name or project id; null for "no section", "no date" and so on. */
  value: string | null;
  title: string;
  items: Item[];
}

/** The task an item stands for. */
export const taskIdOf = (itemId: string) => itemId.split('@')[0];

const isLate = (t: Task, now: string) => !!t.due && (t.due.time ? `${t.due.date}T${t.due.time}` < now : t.due.date < now.slice(0, 10));

function comparer(sort: SortBy) {
  const byDue = (a: Task, b: Task) => {
    if (!a.due || !b.due) return a.due ? -1 : b.due ? 1 : 0;
    return a.due.date.localeCompare(b.due.date) || (a.due.time ?? '99:99').localeCompare(b.due.time ?? '99:99');
  };
  const by: Record<SortBy, (a: Task, b: Task) => number> = {
    manual: (a, b) => a.order - b.order,
    name: (a, b) => a.title.toLowerCase().localeCompare(b.title.toLowerCase()),
    date: (a, b) => byDue(a, b) || a.priority - b.priority,
    priority: (a, b) => a.priority - b.priority || byDue(a, b),
    added: () => 0,
  };
  return (a: Task, b: Task) => by[sort](a, b) || a.created_at.localeCompare(b.created_at) || a.id.localeCompare(b.id);
}

export interface GroupInput {
  group: Grouping;
  sort: SortBy;
  /** In display order. */
  projects?: Pick<Project, 'id' | 'name'>[];
  sections?: Pick<Section, 'id' | 'name' | 'project_id'>[];
  labels?: Pick<Label, 'name'>[];
  /** Keep sections and labels that hold no task (a project's own sections, the columns of a board). */
  showEmpty?: boolean;
  /** The local date and time, like 2026-10-19T14:30. */
  now?: string;
}

export function groupAndSort(tasks: Task[], { group, sort, projects = [], sections = [], labels = [], showEmpty = false, now = localNow() }: GroupInput): Group[] {
  const today = now.slice(0, 10);
  const sorted = [...tasks].sort(comparer(sort));
  const groups: Group[] = [];
  const seen = new Map<string, number>();
  const add = (value: string | null, title: string, list: Task[]) =>
    groups.push({
      key: colKey(value),
      value,
      title,
      items: list.map((task) => {
        const n = seen.get(task.id) ?? 0;
        seen.set(task.id, n + 1);
        return { id: n ? `${task.id}@${n}` : task.id, task };
      }),
    });
  const having = (test: (t: Task) => boolean) => sorted.filter(test);
  /** Adds the group when it has tasks, or always when empty ones are wanted. */
  const some = (value: string | null, title: string, list: Task[]) => (list.length || showEmpty) && add(value, title, list);

  switch (group) {
    case 'none':
      add(null, '', sorted);
      break;
    case 'section': {
      const known = new Set(sections.map((s) => s.id));
      const mixed = new Set(tasks.map((t) => t.project_id)).size > 1;
      // A task whose section was archived or removed shows with the ones that have none, so it is not lost.
      add(null, 'No section', having((t) => !t.section_id || !known.has(t.section_id)));
      for (const s of sections) {
        const project = mixed ? projects.find((p) => p.id === s.project_id)?.name : undefined;
        some(s.id, project ? `${project}, ${s.name}` : s.name, having((t) => t.section_id === s.id));
      }
      break;
    }
    case 'date': {
      const late = having((t) => isLate(t, now));
      if (late.length) add('overdue', 'Overdue', late);
      const planned = having((t) => !!t.due && !isLate(t, now));
      for (const d of [...new Set(planned.map((t) => t.due!.date))].sort()) add(d, dayLabel(d, today), planned.filter((t) => t.due!.date === d));
      some(null, 'No date', having((t) => !t.due));
      break;
    }
    case 'priority':
      for (const p of [1, 2, 3, 4]) add(String(p), p === 4 ? 'No priority' : `Priority ${p}`, having((t) => t.priority === p));
      break;
    case 'label':
      for (const l of labels) some(l.name, l.name, having((t) => t.labels.some((n) => n.toLowerCase() === l.name.toLowerCase())));
      some(null, 'No label', having((t) => !t.labels.length));
      break;
    case 'project':
      for (const p of projects) some(p.id, p.name, having((t) => t.project_id === p.id));
  }
  return groups;
}

/**
 * What a task takes on when it is dropped in a group: that group's section, day, priority, label or project. Null when
 * the group has nothing to give (a task keeps its labels under "No label"), `undefined` when it takes no tasks (Overdue).
 */
export function patchForGroup(group: Grouping, value: string | null, task: Task): TaskPatch | null | undefined {
  switch (group) {
    case 'none':
      return null;
    case 'section':
      return { section_id: value };
    case 'date':
      return value === 'overdue' ? undefined : { due_date: value };
    case 'priority':
      return { priority: Number(value) as Task['priority'] };
    case 'label':
      return value === null || task.labels.some((l) => l.toLowerCase() === value.toLowerCase()) ? null : { labels: [...task.labels, value] };
    case 'project':
      return value ? { project_id: value } : null;
  }
}

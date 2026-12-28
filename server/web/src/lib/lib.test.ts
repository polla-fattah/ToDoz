import { describe, expect, it } from 'vitest';
import type { Project, Section, Task } from '../types';
import { addDays, clock, dayLabel, dueText, dueTone, monthGrid, nextMonday, parseIso, reminderText } from './dates';
import { groupAndSort, patchForGroup, taskIdOf, type Grouping, type GroupInput } from './grouping';
import { colKey, findColumn, moveAcross, NONE, planCommit, reorderWithin } from './order';
import { hashOf, isImage, mimeOf, recordingTime, voiceNoteName } from './files';
import { applyPatch, buildTree, groupByDay, possibleParents, projectTree } from './tasks';

function task(id: string, over: Partial<Task> = {}): Task {
  return {
    id, title: id, description: '', project_id: 'p', section_id: null, parent_id: null, priority: 4, labels: [], due: null,
    deadline: null, duration_minutes: null, reminders: [], place_reminders: [], alert_mode: 'notification', speak_title: false, is_completed: false, completed_at: null, created_at: '', updated_at: '', order: 0, assignee_id: null, assigned_by: null, ...over,
  };
}
const section = (id: string, order: number): Section => ({ id, project_id: 'p', name: id, order, is_archived: false });

describe('dates', () => {
  it('adds days across a month end and finds the next Monday', () => {
    expect(addDays('2026-10-31', 1)).toBe('2026-11-01');
    expect(addDays('2026-03-01', -1)).toBe('2026-02-28');
    expect(nextMonday('2026-10-19')).toBe('2026-10-26'); // a Monday: the following one
    expect(nextMonday('2026-10-21')).toBe('2026-10-26');
    expect(nextMonday('2026-10-25')).toBe('2026-10-26'); // a Sunday
  });

  it('says a stored reminder in words', () => {
    expect(['0m', '1m', '30m', '60m', '90m', '1440m', '2880m'].map((r) => reminderText(r))).toEqual([
      'when due', '1 minute before', '30 minutes before', '1 hour before', '90 minutes before', '1 day before', '2 days before',
    ]);
    expect(reminderText('14:00', true)).toBe('at 14:00');
    expect(reminderText('14:00', false)).toBe('at 2:00 PM');
  });

  it('labels days the way people say them', () => {
    const today = '2026-10-19';
    expect(dayLabel('2026-10-19', today)).toBe('Today');
    expect(dayLabel('2026-10-20', today)).toBe('Tomorrow');
    expect(dayLabel('2026-10-18', today)).toBe('Yesterday');
    expect(dayLabel('2026-10-23', today)).toBe(parseIso('2026-10-23').toLocaleDateString(undefined, { weekday: 'long' }));
    expect(dayLabel('2026-12-01', today)).not.toMatch(/2026/);
    expect(dayLabel('2027-01-05', today)).toMatch(/2027/);
  });

  it('shows times in 12 or 24 hour form', () => {
    expect(clock('17:05', true)).toBe('17:05');
    expect(clock('17:05', false)).toBe('5:05 PM');
    expect(clock('00:30', false)).toBe('12:30 AM');
    expect(clock('12:00', false)).toBe('12:00 PM');
    expect(dueText({ date: '2026-10-20', time: '09:00', recurrence: null }, true, '2026-10-19')).toBe('Tomorrow 09:00');
  });

  it('colours a date by how soon it is', () => {
    const today = '2026-10-19';
    expect(dueTone('2026-10-18', today)).toBe('overdue');
    expect(dueTone('2026-10-19', today)).toBe('today');
    expect(dueTone('2026-10-20', today)).toBe('tomorrow');
    expect(dueTone('2026-10-25', today)).toBe('soon');
    expect(dueTone('2026-10-26', today)).toBe('later');
  });

  it('builds a 6-week month grid that starts on a Monday and holds the month', () => {
    const cells = monthGrid(2026, 9); // October 2026
    expect(cells).toHaveLength(42);
    expect(parseIso(cells[0]).getDay()).toBe(1);
    expect(cells).toContain('2026-10-01');
    expect(cells).toContain('2026-10-31');
  });
});

describe('columns for drag and drop', () => {
  const start = { [NONE]: ['t3'], 'col:a': ['t0', 't1'], 'col:b': ['t2'] };

  it('moves a task into another column before the one it is over, after it when below, last over the column', () => {
    const cols = { ...start };
    expect(moveAcross(cols, 't2', 't0')['col:a']).toEqual(['t2', 't0', 't1']);
    expect(moveAcross(cols, 't2', 't0', true)['col:a']).toEqual(['t0', 't2', 't1']);
    expect(moveAcross(cols, 't2', 'col:a')['col:a']).toEqual(['t0', 't1', 't2']);
    expect(moveAcross(cols, 't2', 'col:a')['col:b']).toEqual([]);
    expect(moveAcross(cols, 't0', 't1')).toBe(cols); // same column: unchanged
  });

  it('reorders inside a column', () => {
    const cols = { ...start };
    expect(reorderWithin(cols, 't1', 't0')['col:a']).toEqual(['t1', 't0']);
    expect(reorderWithin(cols, 't0', 't0')).toBe(cols);
    expect(reorderWithin(cols, 't0', 't2')).toBe(cols); // different columns: moveAcross's job
  });

  it('plans what to send after a drop', () => {
    const before = { ...start };
    const moved = moveAcross(before, 't2', 't0');
    expect(planCommit(before, moved, 't2')).toEqual({ move: { value: 'a' }, order: ['t2', 't0', 't1'] });
    expect(planCommit(before, reorderWithin(before, 't1', 't0'), 't1')).toEqual({ move: null, order: ['t1', 't0'] });
    expect(planCommit(before, before, 't1')).toEqual({ move: null, order: null });
    const toNone = moveAcross(before, 't0', NONE);
    expect(planCommit(before, toNone, 't0').move).toEqual({ value: null });
  });

  it('finds the column of a task or a column key', () => {
    const cols = { ...start };
    expect(findColumn(cols, 't2')).toBe('col:b');
    expect(findColumn(cols, 'col:a')).toBe('col:a');
    expect(findColumn(cols, 'nope')).toBeUndefined();
    expect(colKey(null)).toBe(NONE);
  });
});

describe('grouping and sorting', () => {
  const tasks = [
    task('late', { due: { date: '2026-10-18', time: null, recurrence: null }, priority: 2, labels: ['Home'], order: 3 }),
    task('missed', { due: { date: '2026-10-19', time: '09:00', recurrence: null }, order: 2 }),
    task('today', { due: { date: '2026-10-19', time: '18:00', recurrence: null }, section_id: 'a', labels: ['home', 'Work'], order: 1 }),
    task('free', { priority: 1, section_id: 'gone', project_id: 'q', order: 0 }),
  ];
  const by = (group: Grouping, more: Partial<GroupInput> = {}) =>
    groupAndSort(tasks, { group, sort: 'manual', now: '2026-10-19T12:00', projects: [{ id: 'p', name: 'P' }, { id: 'q', name: 'Q' }], sections: [section('a', 0), section('b', 1)], labels: [{ name: 'Home' }, { name: 'Work' }, { name: 'Unused' }], ...more }).map((g) => [g.title, g.items.map((i) => i.id)]);

  it('groups the way the apps do', () => {
    expect(by('none')).toEqual([['', ['free', 'today', 'missed', 'late']]]);
    expect(by('date')).toEqual([['Overdue', ['missed', 'late']], ['Today', ['today']], ['No date', ['free']]]);
    expect(by('priority')).toEqual([['Priority 1', ['free']], ['Priority 2', ['late']], ['Priority 3', []], ['No priority', ['today', 'missed']]]);
    expect(by('project')).toEqual([['P', ['today', 'missed', 'late']], ['Q', ['free']]]);
  });

  it('keeps empty sections only when asked, and shows tasks of a section that is gone', () => {
    expect(by('section')).toEqual([['No section', ['free', 'missed', 'late']], ['P, a', ['today']]]);
    expect(by('section', { showEmpty: true }).map(([t]) => t)).toEqual(['No section', 'P, a', 'P, b']);
  });

  it('puts a task in every label it has, each place with its own id', () => {
    expect(by('label')).toEqual([['Home', ['today', 'late']], ['Work', ['today@1']], ['No label', ['free', 'missed']]]);
    expect(taskIdOf('today@1')).toBe('today');
  });

  it('sorts by name, date, priority and when added', () => {
    const ids = (sort: GroupInput['sort']) => by('none', { sort })[0][1];
    expect(ids('name')).toEqual(['free', 'late', 'missed', 'today']);
    expect(ids('date')).toEqual(['late', 'missed', 'today', 'free']);
    expect(ids('priority')).toEqual(['free', 'late', 'missed', 'today']);
  });

  it('says what a dropped task takes on', () => {
    const t = tasks[2];
    expect(patchForGroup('section', null, t)).toEqual({ section_id: null });
    expect(patchForGroup('date', '2026-10-20', t)).toEqual({ due_date: '2026-10-20' });
    expect(patchForGroup('date', 'overdue', t)).toBeUndefined();
    expect(patchForGroup('priority', '1', t)).toEqual({ priority: 1 });
    expect(patchForGroup('label', 'Garden', t)).toEqual({ labels: ['home', 'Work', 'Garden'] });
    expect(patchForGroup('label', 'Home', t)).toBeNull();
    expect(patchForGroup('label', null, t)).toBeNull();
    expect(patchForGroup('project', 'q', t)).toEqual({ project_id: 'q' });
  });
});

describe('nested projects', () => {
  const project = (id: string, parent_id: string | null = null): Project => ({ id, name: id, color: null, parent_id, is_favorite: false, is_archived: false, is_inbox: id === 'inbox', order: 0, view_options: null });
  const all = [project('inbox'), project('a'), project('lost', 'archived'), project('a1', 'a'), project('b'), project('a11', 'a1')];
  const ids = (list: { project: Project; depth: number }[]) => list.map((t) => `${t.depth}${t.project.id}`);

  it('are listed under their parent, and at the top when it is gone', () => {
    expect(ids(projectTree(all))).toEqual(['0a', '1a1', '2a11', '0lost', '0b']);
  });

  it('can go three deep and never into themselves', () => {
    expect(ids(possibleParents(all, null))).toEqual(['0a', '1a1', '0lost', '0b']);
    expect(ids(possibleParents(all, 'a1'))).toEqual(['0a', '0lost', '0b']);
    expect(ids(possibleParents(all, 'a'))).toEqual([]);
  });
});

describe('files', () => {
  it('are named and typed the way the apps do it', async () => {
    expect(mimeOf({ name: 'a.PDF', type: '' })).toBe('application/pdf');
    expect(mimeOf({ name: 'n.webm', type: 'audio/webm;codecs=opus' })).toBe('audio/webm');
    expect(mimeOf({ name: 'x', type: '' })).toBe('application/octet-stream');
    expect([isImage({ mime_type: 'image/png' }), isImage({ mime_type: 'image/svg+xml' }), isImage({ mime_type: 'image/heic' })]).toEqual([true, false, false]);
    expect(voiceNoteName(new Date(2026, 9, 5, 7, 4), 'm4a')).toBe('Voice note 2026-10-05 07-04.m4a');
    expect(recordingTime(75)).toBe('01:15');
    expect(await hashOf(new TextEncoder().encode('abc').buffer as ArrayBuffer)).toBe('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  });
});

describe('tasks', () => {
  const base = task('a', { due: { date: '2026-10-19', time: '09:00', recurrence: 'every week' }, section_id: 's' });

  it('applies a patch like the server: clearing the date clears its time and repeat', () => {
    expect(applyPatch(base, { due_date: null }).due).toBeNull();
    expect(applyPatch(base, { due_date: '2026-10-25' }).due).toEqual({ date: '2026-10-25', time: '09:00', recurrence: 'every week' });
    expect(applyPatch(base, { due_time: null }).due).toEqual({ date: '2026-10-19', time: null, recurrence: 'every week' });
    expect(applyPatch(task('b'), { due_date: '2026-10-25' }).due).toEqual({ date: '2026-10-25', time: null, recurrence: null });
  });

  it('moving to another project leaves the section unless one is given', () => {
    expect(applyPatch(base, { project_id: 'q' })).toMatchObject({ project_id: 'q', section_id: null });
    expect(applyPatch(base, { project_id: 'q', section_id: 'x' })).toMatchObject({ project_id: 'q', section_id: 'x' });
    expect(applyPatch(base, { section_id: null }).section_id).toBeNull();
    expect(applyPatch(base, { title: 'new', priority: 1, labels: ['x'] })).toMatchObject({ title: 'new', priority: 1, labels: ['x'] });
  });

  it('nests sub-tasks under their parent and keeps orphans at the top', () => {
    const tree = buildTree([task('p1'), task('c1', { parent_id: 'p1' }), task('c2', { parent_id: 'c1' }), task('o', { parent_id: 'missing' })]);
    expect(tree.map((n) => n.task.id)).toEqual(['p1', 'o']);
    expect(tree[0].children[0].children[0].task.id).toBe('c2');
  });

  it('groups by day in date order, by time inside a day, and skips undated tasks', () => {
    const groups = groupByDay([
      task('late', { due: { date: '2026-10-21', time: '08:00', recurrence: null } }),
      task('early', { due: { date: '2026-10-20', time: null, recurrence: null } }),
      task('later-same-day', { due: { date: '2026-10-21', time: '18:00', recurrence: null } }),
      task('none'),
    ]);
    expect(groups.map((g) => g.date)).toEqual(['2026-10-20', '2026-10-21']);
    expect(groups[1].tasks.map((t) => t.id)).toEqual(['late', 'later-same-day']);
  });
});

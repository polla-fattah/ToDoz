import { useEffect, useRef, useState, type ReactNode } from 'react';
import { Bell, Calendar, ChevronRight, Flag, Folder, Plus, Tag, Trash2, User, X } from 'lucide-react';
import { dueTone, type DueTone } from '../lib/dates';
import { remindLine, whenLine, type Line } from '../lib/lines';
import { useData } from '../state/data';
import { usePrefs } from '../state/prefs';
import { useUi } from '../state/ui';
import { useAutosize } from '../ui/hooks';
import { Comments } from './Comments';
import { AssigneeMenu, LabelsMenu, PRIORITY_NAMES, PriorityMenu, priorityColour, ProjectDot, ProjectMenu } from './pickers';
import { CheckButton } from './TaskRow';
import { RemindEditor, WhenEditor } from './TaskEditors';

type Menu = 'when' | 'remind' | 'priority' | 'project' | 'labels' | 'assignee' | null;

/** One line of the task: what is set, in words. Clicking it opens the one place where that is changed. */
function Row({ icon, line, empty, tone, active, onClick }: { icon: ReactNode; line: Line; empty?: string; tone?: DueTone; active: boolean; onClick?: (e: React.MouseEvent<HTMLElement>) => void }) {
  const set = !!(line.date || line.main);
  return (
    <button className={`line ${active ? 'active' : ''} ${set ? '' : 'empty'}`} disabled={!onClick} aria-haspopup="dialog" aria-expanded={active} onClick={onClick}>
      {icon}
      <span className="line-text">
        <span className="line-main">
          {line.date && <span className={`chip ${tone ?? ''}`}>{line.date}</span>}
          {set ? line.main : empty}
        </span>
        {line.more.map((m) => (
          <span key={m} className="line-more">
            {m}
          </span>
        ))}
      </span>
      {onClick && <ChevronRight size={16} className="line-go" />}
    </button>
  );
}

export function TaskPanel({ id, onClose }: { id: string; onClose: () => void }) {
  const { tasks, sections, ready, projectById, updateTask, deleteTask, addSubtask, canEdit, shareOf, personName, me } = useData();
  const { use24h } = usePrefs();
  const { openTask } = useUi();
  const task = tasks.find((t) => t.id === id);
  const [title, setTitle] = useState(task?.title ?? '');
  const [desc, setDesc] = useState(task?.description ?? '');
  const [menu, setMenu] = useState<Menu>(null);
  const [anchor, setAnchor] = useState<HTMLElement | null>(null);
  const [sub, setSub] = useState('');
  const [confirmDelete, setConfirmDelete] = useState(false);
  const editing = useRef(false);
  const titleRef = useAutosize(title);
  const descRef = useAutosize(desc);

  // The task is gone (completed here or elsewhere, or deleted): there is nothing left to show.
  useEffect(() => {
    if (ready && !task) onClose();
  }, [ready, task, onClose]);

  if (!task) return null;
  const project = projectById(task.project_id);
  const section = sections.find((s) => s.id === task.section_id);
  const when = whenLine(task, use24h);
  const remind = remindLine(task, use24h);
  const subtasks = tasks.filter((t) => t.parent_id === id);
  const may = canEdit(task.project_id); // a read-only member may still set their own reminders and labels
  const share = shareOf(task.project_id);
  const giver = task.assigned_by && task.assigned_by !== task.assignee_id ? personName(task.assigned_by) : '';
  const open = (kind: Menu) => (e: React.MouseEvent<HTMLElement>) => {
    setAnchor(e.currentTarget);
    setMenu(menu === kind ? null : kind);
  };
  const close = () => setMenu(null);

  const saveTitle = () => {
    const t = title.trim();
    if (!t) return setTitle(task.title);
    if (t !== task.title) void updateTask(id, { title: t });
  };
  const saveDesc = () => desc !== task.description && void updateTask(id, { description: desc });

  return (
    <>
      {/* A click beside an open editor closes the editor, not the task too. */}
      <div className="scrim" onMouseDown={() => (editing.current = menu !== null)} onClick={() => (editing.current ? (editing.current = false) : onClose())} />
      <aside className="panel" aria-label="Task details">
        <div className="panel-head">
          <span className="crumb">
            <ProjectDot project={project} /> {project?.name ?? 'Inbox'}
          </span>
          <button className="icon-btn" aria-label="Close" onClick={onClose}>
            <X size={18} />
          </button>
        </div>

        <div className="panel-body">
          <div className="title-row">
            <CheckButton task={task} size={14} />
            <textarea
              ref={titleRef}
              className="title-input"
              rows={1}
              value={title}
              placeholder="Task name"
              maxLength={500}
              readOnly={!may}
              aria-label="Task name"
              onChange={(e) => setTitle(e.target.value.replace(/\n/g, ' '))}
              onBlur={saveTitle}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  e.currentTarget.blur();
                }
              }}
            />
          </div>
          <textarea
            ref={descRef}
            className="desc-input"
            rows={1}
            value={desc}
            placeholder="Description"
            readOnly={!may}
            aria-label="Description"
            onChange={(e) => setDesc(e.target.value)}
            onBlur={saveDesc}
          />

          <div className="lines">
            <Row icon={<Calendar size={18} />} line={when} empty="Add a date" tone={task.due ? dueTone(task.due.date) : undefined} active={menu === 'when'} onClick={may ? open('when') : undefined} />
            <Row icon={<Bell size={18} />} line={remind} empty="Add a reminder" active={menu === 'remind'} onClick={open('remind')} />
            <Row
              icon={<Flag size={18} color={priorityColour(task.priority)} fill={task.priority === 4 ? 'none' : priorityColour(task.priority)} />}
              line={{ main: PRIORITY_NAMES[task.priority], more: [] }}
              active={menu === 'priority'}
              onClick={may ? open('priority') : undefined}
            />
            <Row
              icon={<Folder size={18} />}
              line={{ main: [project?.name ?? 'Inbox', section?.name].filter(Boolean).join(', '), more: [] }}
              active={menu === 'project'}
              onClick={task.parent_id || !may ? undefined : open('project')}
            />
            <Row icon={<Tag size={18} />} line={{ main: task.labels.join(', '), more: [] }} empty="Add labels" active={menu === 'labels'} onClick={open('labels')} />
            {share && (
              <Row
                icon={<User size={18} />}
                line={{ main: task.assignee_id ? `Assigned to ${task.assignee_id === me ? 'you' : personName(task.assignee_id)}` : '', more: task.assignee_id && giver ? [`by ${giver === 'You' ? 'you' : giver}`] : [] }}
                empty={may ? 'Assign to someone' : 'Not assigned'}
                active={menu === 'assignee'}
                onClick={may ? open('assignee') : undefined}
              />
            )}
          </div>

          <div className="section-title">
            Sub-tasks <span className="n">{subtasks.length || ''}</span>
          </div>
          {subtasks.map((s) => (
            <div key={s.id} className="subtask">
              <CheckButton task={s} />
              <span style={{ cursor: 'pointer' }} onClick={() => openTask(s.id)}>
                {s.title}
              </span>
              <ChevronRight size={14} color="var(--text-3)" />
            </div>
          ))}
          {may && (<form
            className="subtask"
            style={{ borderBottom: 0 }}
            onSubmit={(e) => {
              e.preventDefault();
              const t = sub.trim();
              if (!t) return;
              setSub('');
              void addSubtask(task, t);
            }}
          >
            <Plus size={16} color="var(--text-3)" />
            <input
              value={sub}
              onChange={(e) => setSub(e.target.value)}
              placeholder="Add sub-task"
              aria-label="Add sub-task"
              maxLength={500}
              style={{ border: 0, background: 'none', outline: 'none', width: '100%' }}
            />
            <span />
          </form>)}

          <Comments task={task} />
        </div>

        {may && (<div className="panel-foot">
          <button
            className={`btn btn-ghost ${confirmDelete ? 'btn-danger' : ''}`}
            onClick={() => {
              if (!confirmDelete) return setConfirmDelete(true);
              onClose();
              void deleteTask(task);
            }}
            onBlur={() => setConfirmDelete(false)}
          >
            <Trash2 size={15} /> {confirmDelete ? 'Click again to delete' : 'Delete'}
          </button>
        </div>)}
      </aside>

      {menu === 'when' && <WhenEditor anchor={anchor} task={task} onChange={(c) => void updateTask(id, c)} onClose={close} />}
      {menu === 'remind' && <RemindEditor anchor={anchor} task={task} onChange={(c) => void updateTask(id, c)} onClose={close} />}
      {menu === 'priority' && <PriorityMenu anchor={anchor} value={task.priority} onPick={(p) => void updateTask(id, { priority: p })} onClose={close} />}
      {menu === 'labels' && <LabelsMenu anchor={anchor} value={task.labels} onChange={(labels) => void updateTask(id, { labels })} onClose={close} />}
      {menu === 'assignee' && share && <AssigneeMenu anchor={anchor} members={share.members} value={task.assignee_id} onPick={(assignee_id) => void updateTask(id, { assignee_id })} onClose={close} />}
      {menu === 'project' && <ProjectMenu anchor={anchor} value={task.project_id} section={task.section_id} onPick={(project_id, section_id) => void updateTask(id, { project_id, section_id })} onClose={close} />}
    </>
  );
}


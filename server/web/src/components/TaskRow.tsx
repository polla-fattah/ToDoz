import { useRef, useState, type CSSProperties, type HTMLAttributes } from 'react';
import { useDraggable } from '@dnd-kit/core';
import { useSortable } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { Calendar, Check, GripVertical, Flag, ListTree, Pencil, Repeat, Tag, Timer, User } from 'lucide-react';
import { dayLabel, dueText, dueTone, todayIso } from '../lib/dates';
import { durationText } from '../lib/lines';
import { useData } from '../state/data';
import { usePrefs } from '../state/prefs';
import { useUi } from '../state/ui';
import type { Task } from '../types';
import { DatePopover, ProjectDot } from './pickers';

export type DragKind = 'sortable' | 'draggable' | 'none';

interface RowProps {
  task: Task;
  /** Show which project the task is in (lists that mix projects). */
  showProject?: boolean;
  sub?: boolean;
  drag?: DragKind;
  /** Its place in the list, when a task can be in more than one group. */
  itemId?: string;
  /** The first line of the description under the title. */
  showDetails?: boolean;
}

/** What a task's chips say: date, repeat, sub-tasks, labels and (optionally) the project. */
function Meta({ task, showProject }: { task: Task; showProject?: boolean }) {
  const { tasks, projectById, me, personName, shareOf } = useData();
  const { use24h } = usePrefs();
  const who = shareOf(task.project_id) ? task.assignee_id : null;
  const subs = tasks.filter((t) => t.parent_id === task.id).length;
  const project = projectById(task.project_id);
  const has = task.due || task.deadline || task.duration_minutes || subs || task.labels.length || who || showProject;
  if (!has) return null;
  return (
    <div className="meta">
      {task.due && (
        <span className={`chip ${dueTone(task.due.date)}`}>
          {task.due.recurrence ? <Repeat size={12} /> : <Calendar size={12} />}
          {dueText(task.due, use24h)}
        </span>
      )}
      {task.deadline && (
        <span className={`chip ${task.deadline < todayIso() ? 'overdue' : ''}`}>
          <Flag size={12} /> Deadline {dayLabel(task.deadline)}
        </span>
      )}
      {task.duration_minutes && (
        <span className="chip">
          <Timer size={12} /> {durationText(task.duration_minutes)}
        </span>
      )}
      {subs > 0 && (
        <span className="chip">
          <ListTree size={12} /> {subs}
        </span>
      )}
      {who && (
        <span className={`chip ${who === me ? 'soon' : ''}`}>
          <User size={12} /> {personName(who)}
        </span>
      )}
      {task.labels.map((l) => (
        <span key={l} className="chip">
          <Tag size={12} /> {l}
        </span>
      ))}
      {showProject && project && (
        <span className="chip">
          <ProjectDot project={project} /> {project.name}
        </span>
      )}
    </div>
  );
}

/** The round tick: completes an open task, reopens a finished one. A read-only member sees it but cannot press it. */
export function CheckButton({ task, size = 13 }: { task: Task; size?: number }) {
  const { completeTask, reopenTask, completing, canEdit } = useData();
  const done = task.is_completed || completing.has(task.id);
  return (
    <button
      className={`check p${task.priority} ${done ? 'done' : ''}`}
      disabled={!canEdit(task.project_id)}
      aria-label={task.is_completed ? `Mark ${task.title} as not done` : `Complete ${task.title}`}
      onClick={(e) => {
        e.stopPropagation();
        if (task.is_completed) void reopenTask(task.id);
        else completeTask(task);
      }}
    >
      <Check size={size} strokeWidth={3} />
    </button>
  );
}

interface ViewProps extends RowProps {
  rootProps?: HTMLAttributes<HTMLDivElement> & { style?: CSSProperties };
  setNodeRef?: (el: HTMLElement | null) => void;
  handleProps?: Record<string, unknown>;
  dragging?: boolean;
}

function RowView({ task, showProject, sub, showDetails = true, rootProps, setNodeRef, handleProps, dragging }: ViewProps) {
  const { updateTask, canEdit, completing } = useData();
  const { openTask } = useUi();
  const dateBtn = useRef<HTMLButtonElement>(null);
  const [dateOpen, setDateOpen] = useState(false);
  const done = completing.has(task.id);
  const finished = task.is_completed;
  const open = () => !finished && openTask(task.id); // a finished task is ticked off here, and opened by reopening it

  return (
    <div
      ref={setNodeRef}
      {...rootProps}
      className={`task-row ${sub ? 'sub' : ''} ${done ? 'completing' : ''} ${dragging ? 'dragging' : ''} ${finished ? 'finished' : ''}`}
      data-task={task.id}
    >
      <span className="handle" aria-label="Drag to move" {...(handleProps ?? {})} style={{ visibility: handleProps ? 'visible' : 'hidden' }}>
        <GripVertical size={15} />
      </span>
      <CheckButton task={task} />
      <div className="task-main" onClick={open}>
        <div className="task-title">{task.title}</div>
        {showDetails && task.description && <div className="task-desc">{task.description.split('\n')[0]}</div>}
        <Meta task={task} showProject={showProject} />
      </div>
      {!finished && (
        <div className="row-actions">
          {canEdit(task.project_id) && (
            <button ref={dateBtn} className="icon-btn" aria-label="Change date" title="Change date" onClick={() => setDateOpen((v) => !v)}>
              <Calendar size={15} />
            </button>
          )}
          <button className="icon-btn" aria-label="Open" title="Open" onClick={open}>
            <Pencil size={15} />
          </button>
        </div>
      )}
      {dateOpen && (
        <DatePopover
          anchor={dateBtn.current}
          due={task.due}
          onChange={(c) => void updateTask(task.id, c)}
          onClose={() => setDateOpen(false)}
        />
      )}
    </div>
  );
}

function SortableRow(props: RowProps) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: props.itemId ?? props.task.id, data: { type: 'task' } });
  const style: CSSProperties = { transform: CSS.Transform.toString(transform), transition };
  return <RowView {...props} setNodeRef={setNodeRef} rootProps={{ style }} handleProps={{ ...attributes, ...listeners }} dragging={isDragging} />;
}

function DraggableRow(props: RowProps) {
  const { attributes, listeners, setNodeRef, isDragging } = useDraggable({ id: props.task.id, data: { type: 'task' } });
  return <RowView {...props} setNodeRef={setNodeRef} handleProps={{ ...attributes, ...listeners }} dragging={isDragging} />;
}

/** One task in a list. [drag] says whether it can be put in a different place (sortable) or only dropped on a project (draggable). */
export function TaskRow(props: RowProps) {
  const { canEdit } = useData();
  const kind = canEdit(props.task.project_id) ? (props.drag ?? 'none') : 'none';
  if (kind === 'sortable') return <SortableRow {...props} />;
  if (kind === 'draggable') return <DraggableRow {...props} />;
  return <RowView {...props} />;
}

/* ---------------------------------------------------------------- board card */

interface CardLook {
  showProject?: boolean;
  showDetails?: boolean;
}

function CardView({ task, setNodeRef, rootProps, handleProps, dragging, overlay, showProject, showDetails }: CardLook & { task: Task; setNodeRef?: (el: HTMLElement | null) => void; rootProps?: HTMLAttributes<HTMLDivElement>; handleProps?: Record<string, unknown>; dragging?: boolean; overlay?: boolean }) {
  const { completing } = useData();
  const { openTask } = useUi();
  const done = completing.has(task.id);
  return (
    <div
      ref={setNodeRef}
      {...rootProps}
      className={`card ${dragging ? 'dragging' : ''} ${done ? 'completing' : ''} ${overlay ? 'overlay-card' : ''} ${task.is_completed ? 'finished' : ''}`}
      onClick={() => !overlay && !task.is_completed && openTask(task.id)}
    >
      <CheckButton task={task} />
      <div>
        <div className="card-title">{task.title}</div>
        {showDetails && task.description && <div className="task-desc">{task.description.split('\n')[0]}</div>}
        <Meta task={task} showProject={showProject} />
      </div>
      {handleProps && (
        <span className="handle" aria-label="Drag to move" onClick={(e) => e.stopPropagation()} {...handleProps}>
          <GripVertical size={15} />
        </span>
      )}
    </div>
  );
}

export function SortableCard({ task, itemId, ...look }: CardLook & { task: Task; itemId?: string }) {
  const { canEdit } = useData();
  const fixed = task.is_completed || !canEdit(task.project_id);
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: itemId ?? task.id, data: { type: 'task' }, disabled: fixed });
  const style: CSSProperties = { transform: CSS.Transform.toString(transform), transition };
  return <CardView task={task} setNodeRef={setNodeRef} rootProps={{ style }} handleProps={fixed ? undefined : { ...attributes, ...listeners }} dragging={isDragging} {...look} />;
}

/** The copy of a task that follows the pointer while it is dragged. */
export function DragPreview({ task }: { task: Task }) {
  return <CardView task={task} overlay />;
}

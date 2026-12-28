import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { useDroppable, type DragEndEvent, type DragOverEvent } from '@dnd-kit/core';
import { SortableContext, verticalListSortingStrategy } from '@dnd-kit/sortable';
import { ChevronDown, ChevronRight, MoreHorizontal, Pencil, Plus, Trash2 } from 'lucide-react';
import { groupAndSort, patchForGroup, taskIdOf, type Group, type Grouping, type Item } from '../lib/grouping';
import { moveAcross, NONE, planCommit, reorderWithin, type Columns } from '../lib/order';
import { projectTree } from '../lib/tasks';
import { useData, type AddOptions } from '../state/data';
import { useToast } from '../state/toast';
import { useUi } from '../state/ui';
import { Popover } from '../ui/Popover';
import type { Project, Section, Task, ViewOptions } from '../types';
import { InlineAdd } from './InlineAdd';
import { SortableCard, TaskRow } from './TaskRow';

/* ---------------------------------------------------------------- the drag logic, shared by list and board */

function useGroupDrag(base: Columns, group: Grouping, manual: boolean) {
  const ui = useUi();
  const { dropTask, tasks } = useData();
  const { toast } = useToast();
  const [drag, setDrag] = useState<Columns | null>(null);
  const dragRef = useRef<Columns | null>(null);
  const start = useRef<Columns>(base);
  const baseRef = useRef(base);
  baseRef.current = base;

  const set = (c: Columns | null) => {
    dragRef.current = c;
    setDrag(c);
  };

  useEffect(() => {
    const below = (e: DragOverEvent) => {
      const moved = e.active.rect.current.translated;
      return !!moved && !!e.over && moved.top > e.over.rect.top + e.over.rect.height / 2;
    };
    ui.dragHandlers.current = {
      onDragStart: () => {
        start.current = baseRef.current;
        set(baseRef.current);
      },
      onDragOver: (e: DragOverEvent) => {
        if (!e.over || String(e.over.id).startsWith('project:')) return;
        const next = moveAcross(dragRef.current ?? baseRef.current, String(e.active.id), String(e.over.id), below(e));
        if (next !== dragRef.current) set(next);
      },
      onDragEnd: (e: DragEndEvent) => {
        const activeId = String(e.active.id);
        const over = e.over ? String(e.over.id) : null;
        let final = dragRef.current ?? start.current;
        if (over && !over.startsWith('project:')) final = reorderWithin(final, activeId, over);
        const before = start.current;
        set(null);
        if (!over || over.startsWith('project:')) return;
        const plan = planCommit(before, final, activeId);
        if (!plan.move && !plan.order) return;
        if (!plan.move && !manual) {
          toast('This list is sorted automatically. Choose Manual in View to put tasks in your own order.');
          return;
        }
        const task = tasks.find((t) => t.id === taskIdOf(activeId));
        if (!task) return;
        // The task takes the value of the group it lands in: its section, day, priority...
        const patch = plan.move ? patchForGroup(group, plan.move.value, task) : null;
        if (patch === undefined) {
          toast('A task cannot be moved to Overdue. Give it a date instead.');
          return;
        }
        void dropTask(task.id, patch, manual && plan.order ? [...new Set(plan.order.map(taskIdOf))] : null);
      },
      onDragCancel: () => set(null),
    };
    return () => {
      ui.dragHandlers.current = {};
    };
  });

  return drag ?? base;
}

/* ---------------------------------------------------------------- sections */

function SectionMenu({ section, onRename }: { section: Section; onRename: () => void }) {
  const { deleteSection } = useData();
  const [open, setOpen] = useState(false);
  const btn = useRef<HTMLButtonElement>(null);
  return (
    <>
      <button ref={btn} className="icon-btn" aria-label={`Section ${section.name} menu`} onClick={() => setOpen((v) => !v)}>
        <MoreHorizontal size={16} />
      </button>
      {open && (
        <Popover anchor={btn.current} onClose={() => setOpen(false)} alignEnd>
          <button
            className="menu-item"
            onClick={() => {
              setOpen(false);
              onRename();
            }}
          >
            <Pencil size={15} /> Rename
          </button>
          <button
            className="menu-item danger"
            onClick={() => {
              setOpen(false);
              void deleteSection(section);
            }}
          >
            <Trash2 size={15} /> Delete section
          </button>
        </Popover>
      )}
    </>
  );
}

function SectionName({ section, editing, setEditing }: { section: Section; editing: boolean; setEditing: (v: boolean) => void }) {
  const { renameSection, canManage } = useData();
  const [name, setName] = useState(section.name);
  if (!editing) return <span onDoubleClick={() => canManage(section.project_id) && setEditing(true)}>{section.name}</span>;
  const done = () => {
    setEditing(false);
    const n = name.trim();
    if (n && n !== section.name) void renameSection(section.id, n);
    else setName(section.name);
  };
  return (
    <input
      className="nav-input"
      style={{ margin: 0, height: 26, width: 200 }}
      autoFocus
      value={name}
      maxLength={100}
      onChange={(e) => setName(e.target.value)}
      onBlur={done}
      onKeyDown={(e) => {
        if (e.key === 'Enter') done();
        if (e.key === 'Escape') {
          setName(section.name);
          setEditing(false);
        }
      }}
    />
  );
}

function NewSection({ projectId, board }: { projectId: string; board?: boolean }) {
  const { createSection } = useData();
  const [open, setOpen] = useState(false);
  const [name, setName] = useState('');
  const commit = () => {
    const n = name.trim();
    setOpen(false);
    setName('');
    if (n) void createSection(projectId, n);
  };
  if (!open)
    return (
      <div className={board ? 'new-col' : ''} style={board ? undefined : { margin: '10px 0' }}>
        <button
          onClick={() => setOpen(true)}
          className={board ? '' : 'add-inline'}
          style={board ? undefined : { paddingLeft: 4 }}
        >
          <Plus size={16} /> Add section
        </button>
      </div>
    );
  return (
    <div className={board ? 'new-col' : ''}>
      <input
        className="nav-input"
        autoFocus
        placeholder="Section name"
        value={name}
        maxLength={100}
        onChange={(e) => setName(e.target.value)}
        onBlur={commit}
        onKeyDown={(e) => {
          if (e.key === 'Enter') commit();
          if (e.key === 'Escape') {
            setName('');
            setOpen(false);
          }
        }}
      />
    </div>
  );
}

/* ---------------------------------------------------------------- one group */

interface GroupProps {
  group: Group;
  items: Item[];
  /** Finished tasks of the group, when the view shows them: after the open ones, and not to be dragged. */
  done: Task[];
  section?: Section;
  showDetails: boolean;
  showProject: boolean;
  add: AddOptions | null;
  addTo?: string;
}

function RowTree({ item, all, depth = 0, drag, ...look }: { item: Item; all: Item[]; depth?: number; drag: boolean; showProject: boolean; showDetails: boolean }) {
  return (
    <>
      <TaskRow task={item.task} itemId={item.id} sub={depth > 0} drag={depth === 0 && drag ? 'sortable' : 'none'} {...look} />
      {all
        .filter((c) => c.task.parent_id === item.task.id)
        .map((c) => (
          <RowTree key={c.id} item={c} all={all} depth={depth + 1} drag={drag} {...look} />
        ))}
    </>
  );
}

function ListGroup({ group, items, done, section, add, addTo, showHead, ...look }: GroupProps & { showHead: boolean }) {
  const { setNodeRef, isOver } = useDroppable({ id: group.key, data: { type: 'column' } });
  const { canManage, canEdit } = useData();
  const [collapsed, setCollapsed] = useState(false);
  const [editing, setEditing] = useState(false);
  const roots = items.filter((i) => !hasParentIn(i, group.items));
  const count = group.items.length;
  return (
    <div className="group" ref={setNodeRef} style={isOver ? { background: 'color-mix(in srgb, var(--accent) 6%, transparent)', borderRadius: 10 } : undefined}>
      {showHead && (
        <div className={`group-head ${group.value === 'overdue' ? 'overdue' : ''}`}>
          <button className="chev icon-btn" style={{ width: 22, height: 22 }} aria-label={`${collapsed ? 'Expand' : 'Collapse'} ${group.title}`} aria-expanded={!collapsed} onClick={() => setCollapsed((v) => !v)}>
            {collapsed ? <ChevronRight size={15} /> : <ChevronDown size={15} />}
          </button>
          {section ? <SectionName section={section} editing={editing} setEditing={setEditing} /> : <span>{group.title}</span>}
          <span className="n">{count || ''}</span>
          <span className="spacer" />
          {section && canManage(section.project_id) && <SectionMenu section={section} onRename={() => setEditing(true)} />}
        </div>
      )}
      {!collapsed && (
        <>
          <SortableContext items={roots.map((r) => r.id)} strategy={verticalListSortingStrategy}>
            {roots.map((r) => (
              <RowTree key={r.id} item={r} all={group.items} drag={canEdit(r.task.project_id)} {...look} />
            ))}
          </SortableContext>
          {done.map((t) => (
            <TaskRow key={t.id} task={t} {...look} />
          ))}
          {add && <InlineAdd {...add} destination={addTo} />}
        </>
      )}
    </div>
  );
}

function BoardColumn({ group, items, done, section, add, addTo, ...look }: GroupProps) {
  const { setNodeRef, isOver } = useDroppable({ id: group.key, data: { type: 'column' } });
  const { canManage } = useData();
  const [editing, setEditing] = useState(false);
  return (
    <div className={`col ${isOver ? 'over' : ''}`}>
      <div className={`col-head ${group.value === 'overdue' ? 'overdue' : ''}`}>
        {section ? <SectionName section={section} editing={editing} setEditing={setEditing} /> : <span>{group.title || 'Tasks'}</span>}
        <span className="n">{items.length}</span>
        <span className="spacer" />
        {section && canManage(section.project_id) && <SectionMenu section={section} onRename={() => setEditing(true)} />}
      </div>
      <div className="col-cards" ref={setNodeRef}>
        <SortableContext items={items.map((i) => i.id)} strategy={verticalListSortingStrategy}>
          {items.map((i) => (
            <SortableCard key={i.id} itemId={i.id} task={i.task} {...look} />
          ))}
        </SortableContext>
        {done.map((t) => (
          <SortableCard key={t.id} task={t} {...look} />
        ))}
        {items.length + done.length === 0 && <div className="col-empty">{add ? 'Drop tasks here' : 'No tasks'}</div>}
      </div>
      {add && (
        <div className="col-add">
          <InlineAdd {...add} destination={addTo} />
        </div>
      )}
    </div>
  );
}

const hasParentIn = (i: Item, all: Item[]) => !!i.task.parent_id && all.some((x) => x.task.id === i.task.parent_id);

/** What a new task under a group takes on; null where none can be added (Overdue). */
function addOptions(group: Grouping, value: string | null, projectId: string): AddOptions | null {
  if (group === 'section') return { projectId, sectionId: value };
  if (group === 'date') return value === 'overdue' ? null : { projectId, dueDate: value ?? undefined };
  if (group === 'priority') return { projectId, priority: Number(value) as Task['priority'] };
  if (group === 'label') return { projectId, withLabel: value ?? undefined };
  return { projectId };
}

/* ---------------------------------------------------------------- the list or board itself */

interface Props {
  tasks: Task[];
  options: ViewOptions;
  group: Grouping;
  /** The project shown, which tasks can be added to; a filter has none. */
  project?: Project;
  empty: ReactNode;
}

/** Tasks as a list or a board, grouped and sorted as [options] say. Project and filter pages both use it. */
export function Collection({ tasks: all, options, group, project, empty }: Props) {
  const { projects, sections: allSections, labels, canEdit, canManage, inbox } = useData();
  const board = options.layout === 'board';
  const tasks = useMemo(() => (options.showSubtasks ? all : all.filter((t) => !t.parent_id)), [all, options.showSubtasks]);
  const sections = useMemo(() => (project ? allSections.filter((s) => s.project_id === project.id) : allSections), [allSections, project]);
  const groups = useMemo(
    () =>
      groupAndSort(tasks, {
        group,
        sort: options.sort,
        projects: [...(inbox ? [inbox] : []), ...projectTree(projects).map((t) => t.project)],
        sections,
        labels,
        showEmpty: board ? group === 'section' || group === 'label' : group === 'section' && !!project,
      }),
    [tasks, group, options.sort, projects, sections, labels, board, project, inbox],
  );
  const items = useMemo(() => new Map(groups.flatMap((g) => g.items.map((i) => [i.id, i] as const))), [groups]);
  // Drag and drop moves the open tasks; in a list a sub-task goes with its parent.
  const base = useMemo<Columns>(
    () => Object.fromEntries(groups.map((g) => [g.key, g.items.filter((i) => !i.task.is_completed && (board || !hasParentIn(i, g.items))).map((i) => i.id)])),
    [groups, board],
  );
  const cols = useGroupDrag(base, group, options.sort === 'manual');
  const dragging = cols !== base;

  const editable = !!project && canEdit(project.id);
  const bySection = group === 'section' && !!project;
  const visible = groups.filter((g) => g.key !== NONE || group === 'none' || g.items.length > 0 || dragging || (bySection && sections.length === 0));
  const look = { showDetails: options.showDetails, showProject: !project && group !== 'project' };
  const props = (g: Group) => ({
    group: g,
    items: (cols[g.key] ?? []).flatMap((id) => items.get(id) ?? []),
    done: g.items.filter((i) => i.task.is_completed && (board || !hasParentIn(i, g.items))).map((i) => i.task),
    section: group === 'section' ? sections.find((s) => s.id === g.value) : undefined,
    add: editable ? addOptions(group, g.value, project!.id) : null,
    addTo: g.title && group !== 'none' ? g.title : project?.name,
    ...look,
  });

  if (board) {
    return (
      <div className="board">
        {visible.map((g) => (
          <BoardColumn key={g.key} {...props(g)} />
        ))}
        {bySection && canManage(project!.id) && <NewSection projectId={project!.id} board />}
        {!visible.length && empty}
      </div>
    );
  }
  return (
    <>
      {!all.length && !(bySection && sections.length) && empty}
      {visible.map((g) => (
        <ListGroup key={g.key} {...props(g)} showHead={group !== 'none' && !(bySection && g.key === NONE && !sections.length)} />
      ))}
      {bySection && canManage(project!.id) && <NewSection projectId={project!.id} />}
    </>
  );
}

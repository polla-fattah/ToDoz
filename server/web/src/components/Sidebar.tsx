import { useId, useMemo, useState } from 'react';
import { NavLink, useNavigate } from 'react-router-dom';
import { useDroppable } from '@dnd-kit/core';
import { CalendarClock, CalendarDays, CalendarRange, CircleCheckBig, Filter as FilterIcon, Inbox, LogOut, Monitor, Moon, Plus, Search, Sun, Tag, Users } from 'lucide-react';
import { todayIso } from '../lib/dates';
import { projectColour, projectTree } from '../lib/tasks';
import { useIsAdmin } from '../state/admin';
import { useAuth } from '../state/auth';
import { useData } from '../state/data';
import { usePrefs } from '../state/prefs';
import { useUi } from '../state/ui';
import type { Filter, Project } from '../types';
import { BrandMark } from './Brand';
import { FilterDialog } from './FilterDialog';
import { ProjectDialog } from './ProjectDialogs';

const link = ({ isActive }: { isActive: boolean }) => `nav-item${isActive ? ' active' : ''}`;

function ProjectLink({ project, count, depth = 0, again = false }: { project: Project; count: number; depth?: number; /** Listed a second time, under Favorites: tasks are dropped on the other one. */ again?: boolean }) {
  const { shareOf } = useData();
  const own = useId();
  const { id, name } = project;
  const { setNodeRef, isOver } = useDroppable({ id: again ? own : `project:${id}`, data: { type: 'project' }, disabled: again });
  return (
    <NavLink ref={setNodeRef} to={`/project/${id}`} style={depth ? { paddingLeft: 10 + depth * 16 } : undefined} className={(s) => `${link(s)}${isOver ? ' drop-over' : ''}`}>
      <span className="dot" style={{ background: projectColour(project) }} />
      <span className="nav-name">{name}</span>
      {shareOf(id) && <Users size={13} className="nav-shared" aria-label="Shared" />}
      {count > 0 && <span className="count">{count}</span>}
    </NavLink>
  );
}

function FilterLink({ filter }: { filter: Filter }) {
  return (
    <NavLink to={`/filter/${filter.id}`} className={link}>
      <FilterIcon size={15} color={projectColour(filter)} /> <span className="nav-name">{filter.name}</span>
    </NavLink>
  );
}

function InboxLink({ count, id }: { count: number; id: string }) {
  const { setNodeRef, isOver } = useDroppable({ id: `project:${id}`, data: { type: 'project' } });
  return (
    <NavLink ref={setNodeRef} to="/inbox" className={(s) => `${link(s)}${isOver ? ' drop-over' : ''}`}>
      <Inbox size={17} /> Inbox {count > 0 && <span className="count">{count}</span>}
    </NavLink>
  );
}

export function Sidebar({ open }: { open: boolean }) {
  const { projects, labels, filters, tasks, inbox, isMine } = useData();
  const { userName, signOut } = useAuth();
  const admin = useIsAdmin();
  const { theme, cycleTheme } = usePrefs();
  const { openQuickAdd, openPalette } = useUi();
  const navigate = useNavigate();
  const [creating, setCreating] = useState<'project' | 'filter' | null>(null);
  const tree = useMemo(() => projectTree(projects), [projects]);
  const favourites = { projects: tree.filter((t) => t.project.is_favorite), filters: filters.filter((f) => f.is_favorite) };

  const counts = useMemo(() => {
    const today = todayIso();
    const byProject = new Map<string, number>();
    let due = 0;
    for (const t of tasks) {
      if (t.parent_id) continue;
      byProject.set(t.project_id, (byProject.get(t.project_id) ?? 0) + 1);
      if (t.due && t.due.date <= today && isMine(t)) due++;
    }
    return { byProject, due };
  }, [tasks, isMine]);

  const ThemeIcon = theme === 'system' ? Monitor : theme === 'light' ? Sun : Moon;

  return (
    <nav className={`sidebar ${open ? 'open' : ''}`} aria-label="Navigation">
      <div className="brand">
        <BrandMark size={44} />
      </div>
      <button className="add-btn" onClick={() => openQuickAdd()}>
        <Plus size={18} strokeWidth={2.5} /> Add task <kbd>Q</kbd>
      </button>
      <button className="nav-item" onClick={openPalette}>
        <Search size={17} /> Search <span className="count">Ctrl K</span>
      </button>

      <div className="side-scroll">
        <InboxLink id={inbox?.id ?? 'inbox'} count={counts.byProject.get(inbox?.id ?? 'inbox') ?? 0} />
        <NavLink to="/today" className={link}>
          <CalendarDays size={17} /> Today {counts.due > 0 && <span className="count">{counts.due}</span>}
        </NavLink>
        <NavLink to="/upcoming" className={link}>
          <CalendarRange size={17} /> Upcoming
        </NavLink>
        <NavLink to="/calendar" className={link}>
          <CalendarClock size={17} /> Calendar
        </NavLink>
        <NavLink to="/completed" className={link}>
          <CircleCheckBig size={17} /> Completed
        </NavLink>
        {admin && (
          <NavLink to="/people" className={link}>
            <Users size={17} /> People
          </NavLink>
        )}

        {(favourites.projects.length > 0 || favourites.filters.length > 0) && (
          <>
            <div className="nav-head">
              <span>Favorites</span>
            </div>
            {favourites.projects.map(({ project: p }) => (
              <ProjectLink key={p.id} project={p} count={counts.byProject.get(p.id) ?? 0} again />
            ))}
            {favourites.filters.map((f) => (
              <FilterLink key={f.id} filter={f} />
            ))}
          </>
        )}

        <div className="nav-head">
          <span>Projects</span>
          <button className="icon-btn" aria-label="New project" title="New project" onClick={() => setCreating('project')}>
            <Plus size={16} />
          </button>
        </div>
        {tree.map(({ project: p, depth }) => (
          <ProjectLink key={p.id} project={p} depth={depth} count={counts.byProject.get(p.id) ?? 0} />
        ))}

        <div className="nav-head">
          <span>Filters</span>
          <button className="icon-btn" aria-label="New filter" title="New filter" onClick={() => setCreating('filter')}>
            <Plus size={16} />
          </button>
        </div>
        {filters.map((f) => (
          <FilterLink key={f.id} filter={f} />
        ))}

        {labels.length > 0 && (
          <>
            <div className="nav-head">
              <span>Labels</span>
            </div>
            {labels.map((l) => (
              <NavLink key={l.id} to={`/label/${l.id}`} className={link}>
                <Tag size={16} /> {l.name}
              </NavLink>
            ))}
          </>
        )}
      </div>

      <div className="sidebar-foot">
        <span className="avatar">{(userName.trim()[0] ?? '?').toUpperCase()}</span>
        <span className="who">{userName || 'Signed in'}</span>
        <button className="icon-btn" onClick={cycleTheme} aria-label={`Theme: ${theme}`} title={`Theme: ${theme}`}>
          <ThemeIcon size={16} />
        </button>
        <button className="icon-btn" onClick={() => void signOut()} aria-label="Sign out" title="Sign out">
          <LogOut size={16} />
        </button>
      </div>
      {creating === 'project' && <ProjectDialog onClose={() => setCreating(null)} onMade={(id) => navigate(`/project/${id}`)} />}
      {creating === 'filter' && <FilterDialog onClose={() => setCreating(null)} onSaved={(id) => navigate(`/filter/${id}`)} />}
    </nav>
  );
}

import { useEffect, useMemo, useRef, useState } from 'react';
import { Heart, HeartOff, MoreHorizontal, Pencil, Rows3, Trash2, UserPlus, Users } from 'lucide-react';
import { useNavigate, useParams } from 'react-router-dom';
import { api } from '../api';
import { Collection } from '../components/Collection';
import { EmptyState, PageHeader, Skeleton } from '../components/Page';
import { DeleteProjectDialog, ProjectDialog } from '../components/ProjectDialogs';
import { ShareDialog } from '../components/ShareDialog';
import { ViewButton } from '../components/ViewOptions';
import { DEFAULT_VIEW } from '../lib/grouping';
import { useData } from '../state/data';
import { usePrefs } from '../state/prefs';
import { Popover } from '../ui/Popover';
import type { Project, Task } from '../types';
import { CalendarView } from './CalendarView';

/** The project's own menu. What a member may not do to a shared project is left out. */
function ProjectActions({ project }: { project: Project }) {
  const { updateProject, canManage, shareOf } = useData();
  const navigate = useNavigate();
  const [open, setOpen] = useState(false);
  const [dialog, setDialog] = useState<'edit' | 'share' | 'delete' | null>(null);
  const btn = useRef<HTMLButtonElement>(null);
  const shared = shareOf(project.id);
  const show = (d: typeof dialog) => () => {
    setOpen(false);
    setDialog(d);
  };
  return (
    <>
      <button ref={btn} className="icon-btn" aria-label="Project menu" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen((v) => !v)}>
        <MoreHorizontal size={18} />
      </button>
      {open && (
        <Popover anchor={btn.current} onClose={() => setOpen(false)} alignEnd label="Project menu">
          <button className="menu-item" onClick={show('edit')}>
            <Pencil size={15} /> Edit project
          </button>
          <button className="menu-item" onClick={show('share')}>
            {shared ? <Users size={15} /> : <UserPlus size={15} />} {shared ? 'People in this project' : 'Share project'}
          </button>
          <button
            className="menu-item"
            onClick={() => {
              setOpen(false);
              void updateProject(project.id, { is_favorite: !project.is_favorite });
            }}
          >
            {project.is_favorite ? <HeartOff size={15} /> : <Heart size={15} />} {project.is_favorite ? 'Remove from favorites' : 'Add to favorites'}
          </button>
          {canManage(project.id) && (
            <button className="menu-item danger" onClick={show('delete')}>
              <Trash2 size={15} /> Delete project
            </button>
          )}
        </Popover>
      )}
      {dialog === 'edit' && <ProjectDialog project={project} onClose={() => setDialog(null)} />}
      {dialog === 'share' && <ShareDialog project={project} onClose={() => setDialog(null)} onLeft={() => navigate('/today')} />}
      {dialog === 'delete' && <DeleteProjectDialog project={project} onClose={() => setDialog(null)} onDeleted={() => navigate('/today')} />}
    </>
  );
}

/** The finished tasks of a project, fetched only while the view shows them. */
function useCompleted(projectId: string, wanted: boolean, tasks: Task[]): Task[] {
  const [done, setDone] = useState<Task[]>([]);
  useEffect(() => {
    if (!wanted) return setDone([]);
    let alive = true;
    api
      .completedIn(projectId)
      .then((list) => alive && setDone(list))
      .catch(() => alive && setDone([]));
    return () => {
      alive = false;
    };
  }, [projectId, wanted, tasks]); // asked again when a task is ticked or reopened
  return done;
}

export function ProjectView({ inbox }: { inbox?: boolean }) {
  const params = useParams();
  const { ready, projects, tasks, inbox: inboxProject, updateProject, canEdit, shareOf } = useData();
  const { layoutOf } = usePrefs();
  const projectId = inbox ? (inboxProject?.id ?? 'inbox') : (params.id ?? '');
  const project = projects.find((p) => p.id === projectId);
  const options = project?.view_options ?? { ...DEFAULT_VIEW, layout: inbox ? 'list' : layoutOf(projectId) };
  const open = useMemo(() => tasks.filter((t) => t.project_id === projectId), [tasks, projectId]);
  const done = useCompleted(projectId, options.showCompleted && options.layout !== 'calendar', tasks);
  const shown = useMemo(() => [...open, ...done.filter((d) => !open.some((t) => t.id === d.id))], [open, done]);

  if (!ready || !project) {
    return (
      <div className="scroll">
        <div className="page">
          {ready ? (
            <EmptyState icon={Rows3} title="This project is not here">
              It may have been deleted or archived on another device.
            </EmptyState>
          ) : (
            <Skeleton />
          )}
        </div>
      </div>
    );
  }

  const count = open.filter((t) => !t.parent_id).length;
  const share = shareOf(projectId);
  const sub = [count ? `${count} task${count === 1 ? '' : 's'}` : '', share && share.members.length > 1 ? `${share.members.length} people` : '', share?.myRole === 'viewer' ? 'read only' : ''].filter(Boolean).join(', ');
  const actions = (
    <>
      <ViewButton options={options} defaultGroup="section" isProject onChange={(view_options) => void updateProject(projectId, { view_options })} />
      {!project.is_inbox && <ProjectActions project={project} />}
    </>
  );
  if (options.layout === 'calendar') {
    return <CalendarView tasksOverride={options.showSubtasks ? open : open.filter((t) => !t.parent_id)} title={project.name} actions={actions} projectId={projectId} />;
  }
  const body = (
    <Collection
      key={projectId}
      tasks={shown}
      options={options}
      group={options.group ?? 'section'}
      project={project}
      empty={
        <EmptyState icon={Rows3} title={inbox ? 'Your inbox is empty' : canEdit(projectId) ? 'A fresh start' : 'No tasks yet'}>
          {inbox ? 'Anything you add without a project lands here.' : canEdit(projectId) ? 'Add the first task below.' : 'You can look at this project, not change it.'}
        </EmptyState>
      }
    />
  );
  const header = <PageHeader title={project.name} sub={sub} actions={actions} />;
  return options.layout === 'board' ? (
    <div className="scroll">
      <div className="page wide">
        {header}
      </div>
      {body}
    </div>
  ) : (
    <div className="scroll">
      <div className="page">
        {header}
        {body}
      </div>
    </div>
  );
}

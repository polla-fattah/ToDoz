import { useEffect, useMemo, useRef, useState } from 'react';
import { Filter as FilterIcon, Heart, HeartOff, MoreHorizontal, Pencil, Trash2 } from 'lucide-react';
import { useNavigate, useParams } from 'react-router-dom';
import { api } from '../api';
import { Collection } from '../components/Collection';
import { FilterDialog } from '../components/FilterDialog';
import { EmptyState, PageHeader, Skeleton } from '../components/Page';
import { TaskRow } from '../components/TaskRow';
import { ViewButton } from '../components/ViewOptions';
import { localNow } from '../lib/dates';
import { DEFAULT_VIEW } from '../lib/grouping';
import { useData } from '../state/data';
import { usePrefs } from '../state/prefs';
import { useDebounced } from '../ui/hooks';
import { Popover } from '../ui/Popover';
import type { Filter, FilterResult } from '../types';
import { CalendarView } from './CalendarView';

function FilterActions({ filter, onEdit }: { filter: Filter; onEdit: () => void }) {
  const { saveFilter, deleteFilter } = useData();
  const navigate = useNavigate();
  const [open, setOpen] = useState(false);
  const btn = useRef<HTMLButtonElement>(null);
  const then = (run: () => void) => () => {
    setOpen(false);
    run();
  };
  return (
    <>
      <button ref={btn} className="icon-btn" aria-label="Filter menu" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen((v) => !v)}>
        <MoreHorizontal size={18} />
      </button>
      {open && (
        <Popover anchor={btn.current} onClose={() => setOpen(false)} alignEnd label="Filter menu">
          <button className="menu-item" onClick={then(onEdit)}>
            <Pencil size={15} /> Edit filter
          </button>
          <button className="menu-item" onClick={then(() => void saveFilter(filter.id, { is_favorite: !filter.is_favorite }))}>
            {filter.is_favorite ? <HeartOff size={15} /> : <Heart size={15} />} {filter.is_favorite ? 'Remove from favorites' : 'Add to favorites'}
          </button>
          <button
            className="menu-item danger"
            onClick={then(() => {
              navigate('/today');
              void deleteFilter(filter);
            })}
          >
            <Trash2 size={15} /> Delete filter
          </button>
        </Popover>
      )}
    </>
  );
}

/** The tasks a saved filter finds. The server reads the query, so it means the same here as in the apps. */
export function FilterView() {
  const { id } = useParams();
  const { ready, filters, tasks, saveFilter } = useData();
  const { weekStart } = usePrefs();
  const filter = filters.find((f) => f.id === id);
  const query = filter?.query;
  const [found, setFound] = useState<{ query: string; result: FilterResult } | null>(null);
  const [problem, setProblem] = useState('');
  const [editing, setEditing] = useState(false);
  const settled = useDebounced(tasks, 150); // a change to any task may add it to the filter or take it out

  useEffect(() => {
    if (!query) return;
    let alive = true;
    api
      .runFilter(query, localNow(), weekStart)
      .then((result) => {
        if (!alive) return;
        setFound({ query, result });
        setProblem('');
      })
      .catch((e: unknown) => alive && setProblem(e instanceof Error ? e.message : 'Could not run the filter.'));
    return () => {
      alive = false;
    };
  }, [query, settled, weekStart]);

  const lists = useMemo(() => {
    const byId = new Map(tasks.map((t) => [t.id, t]));
    return found?.query === query ? (found?.result.lists?.map((l) => ({ query: l.query, tasks: l.task_ids.flatMap((t) => byId.get(t) ?? []) })) ?? null) : null;
  }, [found, query, tasks]);
  const wrong = found?.query === query ? found?.result.error : undefined;

  if (!filter) {
    return (
      <div className="scroll">
        <div className="page">{ready ? <EmptyState icon={FilterIcon} title="This filter is not here">It may have been deleted on another device.</EmptyState> : <Skeleton />}</div>
      </div>
    );
  }
  const options = filter.view_options ?? DEFAULT_VIEW;
  const group = options.layout === 'board' ? 'priority' : 'none';
  const actions = (
    <>
      <ViewButton options={options} defaultGroup={group} isProject={false} onChange={(view_options) => void saveFilter(filter.id, { view_options })} />
      <FilterActions filter={filter} onEdit={() => setEditing(true)} />
    </>
  );
  const dialog = editing && <FilterDialog filter={filter} onClose={() => setEditing(false)} />;
  const single = lists?.length === 1 ? lists[0].tasks : null;
  if (single && options.layout === 'calendar') {
    return (
      <>
        <CalendarView tasksOverride={options.showSubtasks ? single : single.filter((t) => !t.parent_id)} title={filter.name} actions={actions} />
        {dialog}
      </>
    );
  }
  const nothing = (
    <EmptyState icon={FilterIcon} title="Nothing matches">
      No open task fits “{filter.query}”.
    </EmptyState>
  );
  const list = single && <Collection key={filter.id} tasks={single} options={options} group={options.group ?? group} empty={nothing} />;
  const board = !!single && options.layout === 'board';
  return (
    <div className="scroll">
      <div className={board ? 'page wide' : 'page'}>
        <PageHeader title={filter.name} sub={filter.query} actions={actions} />
        {!lists && !wrong && !problem && <Skeleton />}
        {!lists && problem && <EmptyState icon={FilterIcon} title="Could not run this filter">{problem}</EmptyState>}
        {wrong && (
          <EmptyState icon={FilterIcon} title={wrong.message}>
            <button className="btn btn-primary" onClick={() => setEditing(true)}>
              Edit the filter
            </button>
          </EmptyState>
        )}
        {!board && list}
        {lists &&
          !single &&
          lists.map((l, i) => (
            <div className="group" key={i}>
              <div className="group-head">
                <span>{l.query}</span> <span className="n">{l.tasks.length}</span>
              </div>
              {l.tasks.map((t) => (
                <TaskRow key={t.id} task={t} showProject showDetails={options.showDetails} />
              ))}
            </div>
          ))}
      </div>
      {board && list}
      {dialog}
    </div>
  );
}

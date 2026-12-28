import { useRef, useState } from 'react';
import { CalendarDays, KanbanSquare, List, SlidersHorizontal } from 'lucide-react';
import { GROUP_NAMES, SORT_NAMES, type Grouping, type SortBy } from '../lib/grouping';
import { Popover } from '../ui/Popover';
import type { ViewOptions } from '../types';

const LAYOUTS = [
  ['list', 'List', List],
  ['board', 'Board', KanbanSquare],
  ['calendar', 'Calendar', CalendarDays],
] as const;

interface Props {
  options: ViewOptions;
  defaultGroup: Grouping;
  /** A filter mixes projects, so it can group by them too. */
  isProject: boolean;
  onChange: (o: ViewOptions) => void;
}

/** One button for everything about how a list is shown: layout, grouping, sorting and what to leave out. */
export function ViewButton({ options, defaultGroup, isProject, onChange }: Props) {
  const [open, setOpen] = useState(false);
  const btn = useRef<HTMLButtonElement>(null);
  const groups: Grouping[] = isProject ? ['section', 'none', 'date', 'priority', 'label'] : ['none', 'project', 'section', 'date', 'priority', 'label'];
  const set = (patch: Partial<ViewOptions>) => onChange({ ...options, ...patch });
  const Icon = LAYOUTS.find(([id]) => id === options.layout)?.[2] ?? SlidersHorizontal;
  const flag = (key: 'showCompleted' | 'showSubtasks' | 'showDetails', label: string) => (
    <label className="editor-switch">
      {label}
      <input type="checkbox" checked={options[key]} onChange={(e) => set({ [key]: e.target.checked })} />
    </label>
  );
  return (
    <>
      <button ref={btn} className="btn btn-sm" aria-haspopup="dialog" aria-expanded={open} onClick={() => setOpen((v) => !v)}>
        <Icon size={15} /> View
      </button>
      {open && (
        <Popover anchor={btn.current} onClose={() => setOpen(false)} alignEnd className="editor view-pop" label="View">
          <div className="seg" role="group" aria-label="Layout">
            {LAYOUTS.map(([id, name, I]) => (
              <button key={id} className={options.layout === id ? 'on' : ''} aria-pressed={options.layout === id} onClick={() => set({ layout: id })}>
                <I size={15} /> {name}
              </button>
            ))}
          </div>
          {options.layout !== 'calendar' && (
            <>
              <label className="view-row">
                Group by
                <select value={options.group ?? defaultGroup} onChange={(e) => set({ group: e.target.value as Grouping })}>
                  {groups.map((g) => (
                    <option key={g} value={g}>
                      {GROUP_NAMES[g]}
                    </option>
                  ))}
                </select>
              </label>
              <label className="view-row">
                Sort by
                <select value={options.sort} onChange={(e) => set({ sort: e.target.value as SortBy })}>
                  {(Object.keys(SORT_NAMES) as SortBy[]).map((s) => (
                    <option key={s} value={s}>
                      {SORT_NAMES[s]}
                    </option>
                  ))}
                </select>
              </label>
              {isProject && flag('showCompleted', 'Show completed tasks')}
            </>
          )}
          {flag('showSubtasks', 'Show sub-tasks')}
          {options.layout !== 'calendar' && flag('showDetails', 'Show descriptions')}
        </Popover>
      )}
    </>
  );
}

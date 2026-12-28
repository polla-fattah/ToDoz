import { useEffect, useRef, useState, type FormEvent } from 'react';
import { api } from '../api';
import { localNow } from '../lib/dates';
import { useData } from '../state/data';
import { usePrefs } from '../state/prefs';
import { useAutosize, useDebounced } from '../ui/hooks';
import { Modal } from '../ui/Modal';
import type { Filter, FilterResult } from '../types';
import { ColourPicker } from './ProjectDialogs';

/** The examples the apps show (packages/taskflow_core/lib/filter.dart). */
const EXAMPLES: [string, string][] = [
  ['today | overdue', 'Due today or late'],
  ['(today | overdue) & p1', 'Urgent and due'],
  ['#Work & !subtask', 'Top-level tasks in Work'],
  ['no date & no labels', 'Nothing planned yet'],
  ['7 days & !recurring', 'Due this week, not repeating'],
  ['search: invoice', 'Mentions “invoice”'],
  ['p1 & overdue, p4 & today', 'Two lists in one view'],
];

/** Makes or changes a saved filter. The query is checked while it is typed. */
export function FilterDialog({ filter, onClose, onSaved }: { filter?: Filter; onClose: () => void; onSaved?: (id: string) => void }) {
  const { saveFilter } = useData();
  const { weekStart } = usePrefs();
  const [name, setName] = useState(filter?.name ?? '');
  const [query, setQuery] = useState(filter?.query ?? '');
  const [color, setColor] = useState(filter?.color ?? 0xff4180ff);
  const [result, setResult] = useState<(FilterResult & { of: string }) | null>(null);
  const [busy, setBusy] = useState(false);
  const typed = useDebounced(query, 250);
  const box = useAutosize(query);
  const asked = useRef(0);

  useEffect(() => {
    const mine = ++asked.current;
    if (!typed.trim()) return setResult(null);
    api
      .runFilter(typed, localNow(), weekStart)
      .then((r) => mine === asked.current && setResult({ ...r, of: typed }))
      .catch(() => mine === asked.current && setResult(null));
  }, [typed, weekStart]);

  const now = result?.of === query ? result : null;
  const wrong = now?.error;
  const found = now?.lists ? new Set(now.lists.flatMap((l) => l.task_ids)).size : null;

  async function save(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    const saved = await saveFilter(filter?.id ?? null, { name: name.trim(), query: query.trim(), color });
    setBusy(false);
    if (!saved) return;
    onSaved?.(saved.id);
    onClose();
  }

  return (
    <Modal title={filter ? 'Edit filter' : 'New filter'} onClose={onClose}>
      <form onSubmit={(e) => void save(e)}>
        <label className="field">
          Name
          <input autoFocus value={name} maxLength={100} onChange={(e) => setName(e.target.value)} />
        </label>
        <label className="field">
          Show tasks that match
          <span className="query">
            {/* The same text underneath, so the part that cannot be read gets a red line under it. */}
            <span className="query-under" aria-hidden="true">
              {wrong ? (
                <>
                  {query.slice(0, wrong.start)}
                  <mark>{query.slice(wrong.start, Math.max(wrong.end, wrong.start + 1)) || '\u00a0'}</mark>
                  {query.slice(Math.max(wrong.end, wrong.start + 1))}
                </>
              ) : (
                query
              )}
            </span>
            <textarea
              ref={box}
              rows={1}
              value={query}
              placeholder="today | overdue"
              maxLength={2000}
              spellCheck={false}
              aria-invalid={!!wrong}
              aria-describedby="query-says"
              onChange={(e) => setQuery(e.target.value.replace(/\n/g, ' '))}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  e.currentTarget.form?.requestSubmit();
                }
              }}
            />
          </span>
        </label>
        <p id="query-says" className={`query-says ${wrong ? 'wrong' : ''}`} role="status">
          {wrong ? wrong.message : found !== null ? `${found} open task${found === 1 ? ' matches' : 's match'} right now` : '\u00a0'}
        </p>
        <ColourPicker value={color} onPick={setColor} />
        {!query.trim() && (
          <div className="examples">
            <span>Start from an example</span>
            {EXAMPLES.map(([q, what]) => (
              <button key={q} type="button" onClick={() => setQuery(q)}>
                <code>{q}</code> {what}
              </button>
            ))}
          </div>
        )}
        <div className="dialog-foot">
          <span className="spacer" />
          <button type="button" className="btn btn-ghost" onClick={onClose}>
            Cancel
          </button>
          <button className="btn btn-primary" disabled={busy || !name.trim() || !query.trim() || !!wrong}>
            Save
          </button>
        </div>
      </form>
    </Modal>
  );
}

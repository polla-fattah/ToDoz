import { useEffect, useState, type ReactNode } from 'react';
import { AlarmClock, Bell, Calendar, Clock, Flag, MapPin, Plus, Repeat, Timer, X } from 'lucide-react';
import { api } from '../api';
import { dayLabel, reminderText } from '../lib/dates';
import { capital, durationText, placeText } from '../lib/lines';
import { useToast } from '../state/toast';
import { usePrefs } from '../state/prefs';
import { Popover } from '../ui/Popover';
import type { Place, Task, TaskPatch } from '../types';
import { MonthPicker, QuickDates, REPEATS } from './pickers';

interface EditorProps {
  anchor: HTMLElement | null;
  task: Task;
  onChange: (patch: TaskPatch) => void;
  onClose: () => void;
}

function Editor({ title, anchor, onClose, children }: { title: string; anchor: HTMLElement | null; onClose: () => void; children: ReactNode }) {
  return (
    <Popover anchor={anchor} onClose={onClose} className="editor" beside label={title}>
      <div className="editor-head">
        <h2>{title}</h2>
        <button className="editor-done" onClick={onClose}>
          Done
        </button>
      </div>
      {children}
    </Popover>
  );
}

/** The cross that takes a value off; it keeps its room when there is nothing to take off, so values stay in line. */
function Clear({ label, shown, onClick }: { label: string; shown: boolean; onClick: () => void }) {
  return shown ? (
    <button className="icon-btn" aria-label={label} title={label} onClick={onClick}>
      <X size={15} />
    </button>
  ) : (
    <span className="no-clear" />
  );
}

const DURATIONS = [15, 30, 45, 60, 90, 120, 180, 240, 480, 1440];

/** Everything about when: date, time, how long it takes, repeat and deadline. */
export function WhenEditor({ anchor, task, onChange, onClose }: EditorProps) {
  const { due, deadline, duration_minutes: takes } = task;
  const [open, setOpen] = useState<'date' | 'deadline' | null>(due || deadline || takes ? null : 'date');
  const toggle = (what: 'date' | 'deadline') => setOpen(open === what ? null : what);
  const pick = (patch: TaskPatch) => {
    onChange(patch);
    setOpen(null);
  };
  return (
    <Editor title="When" anchor={anchor} onClose={onClose}>
      <div className="editor-row">
        <Calendar size={17} />
        <button className="editor-main" aria-expanded={open === 'date'} onClick={() => toggle('date')}>
          Date <span className={due ? 'val' : 'val none'}>{due ? dayLabel(due.date) : 'None'}</span>
        </button>
        <Clear label="Remove date" shown={!!due} onClick={() => pick({ due_date: null })} />
      </div>
      {open === 'date' && (
        <div className="editor-open">
          <QuickDates onPick={(iso) => pick({ due_date: iso })} />
          <MonthPicker value={due?.date ?? null} onPick={(iso) => pick({ due_date: iso })} />
        </div>
      )}
      <label className={`editor-row ${due ? '' : 'off'}`}>
        <Clock size={17} />
        <span className="editor-main">
          Time
          <input type="time" className={due?.time ? 'val' : 'val none'} value={due?.time ?? ''} disabled={!due} onChange={(e) => e.target.value && onChange({ due_time: e.target.value })} />
        </span>
        <Clear label="Remove time" shown={!!due?.time} onClick={() => onChange({ due_time: null })} />
      </label>
      <label className="editor-row">
        <Timer size={17} />
        <span className="editor-main">
          Takes
          <select className={takes ? 'val' : 'val none'} value={takes ?? ''} onChange={(e) => onChange({ duration_minutes: e.target.value ? Number(e.target.value) : null })}>
            <option value="">Not set</option>
            {[...new Set([...DURATIONS, ...(takes ? [takes] : [])])]
              .sort((a, b) => a - b)
              .map((m) => (
                <option key={m} value={m}>
                  {durationText(m)}
                </option>
              ))}
          </select>
        </span>
        <span className="no-clear" />
      </label>
      <label className={`editor-row ${due ? '' : 'off'}`}>
        <Repeat size={17} />
        <span className="editor-main">
          Repeat
          <select className={due?.recurrence ? 'val' : 'val none'} value={due?.recurrence ?? ''} disabled={!due} onChange={(e) => onChange({ recurrence: e.target.value || null })}>
            {REPEATS.map(([v, text]) => (
              <option key={v} value={v}>
                {v ? text : 'Never'}
              </option>
            ))}
            {due?.recurrence && !REPEATS.some(([v]) => v === due.recurrence) && <option value={due.recurrence}>{due.recurrence}</option>}
          </select>
        </span>
        <span className="no-clear" />
      </label>
      <div className="editor-row">
        <Flag size={17} />
        <button className="editor-main" aria-expanded={open === 'deadline'} onClick={() => toggle('deadline')}>
          Deadline <span className={deadline ? 'val' : 'val none'}>{deadline ? dayLabel(deadline) : 'None'}</span>
        </button>
        <Clear label="Remove deadline" shown={!!deadline} onClick={() => pick({ deadline: null })} />
      </div>
      {open === 'deadline' && (
        <div className="editor-open">
          <MonthPicker value={deadline} onPick={(iso) => pick({ deadline: iso })} />
        </div>
      )}
    </Editor>
  );
}

const BEFORE = ['0m', '10m', '30m', '60m', '1440m'];

/** Everything about being reminded: at a time, at a place, and how loudly. */
export function RemindEditor({ anchor, task, onChange, onClose }: EditorProps) {
  const { use24h } = usePrefs();
  const [adding, setAdding] = useState<'time' | 'place' | null>(null);
  const [at, setAt] = useState('');
  const alarm = task.alert_mode === 'alarm';
  const addTime = (spec: string) => {
    if (!task.reminders.includes(spec)) onChange({ reminders: [...task.reminders, spec] });
    setAdding(null);
    setAt('');
  };
  return (
    <Editor title="Remind me" anchor={anchor} onClose={onClose}>
      {task.reminders.map((r) => (
        <div key={r} className="editor-row">
          <Clock size={17} />
          <span className="editor-main">{capital(reminderText(r, use24h))}</span>
          <Clear label={`Remove ${reminderText(r, use24h)}`} shown onClick={() => onChange({ reminders: task.reminders.filter((x) => x !== r) })} />
        </div>
      ))}
      {task.place_reminders.map((r) => (
        <div key={`${r.place_id} ${r.trigger}`} className="editor-row">
          <MapPin size={17} />
          <span className="editor-main">{placeText(r)}</span>
          <Clear label={`Remove ${placeText(r)}`} shown onClick={() => onChange({ place_reminders: task.place_reminders.filter((x) => x !== r) })} />
        </div>
      ))}
      <button className="editor-row add" aria-expanded={adding === 'time'} onClick={() => setAdding(adding === 'time' ? null : 'time')}>
        <Plus size={17} /> At a time
      </button>
      {adding === 'time' && (
        <div className="editor-open">
          {task.due?.time ? (
            BEFORE.filter((b) => !task.reminders.includes(b)).map((b) => (
              <button key={b} className="menu-item" onClick={() => addTime(b)}>
                {capital(reminderText(b))}
              </button>
            ))
          ) : (
            <p className="editor-note">Give the task a time to be reminded some minutes before it.</p>
          )}
          <form
            className="editor-form"
            onSubmit={(e) => {
              e.preventDefault();
              if (at) addTime(at);
            }}
          >
            <span>At</span>
            <input type="time" aria-label="Time of day" value={at} onChange={(e) => setAt(e.target.value)} />
            <button className="btn btn-sm btn-primary" disabled={!at}>
              Add
            </button>
          </form>
          {!task.due && <p className="editor-note">A time of day needs a date on the task too.</p>}
        </div>
      )}
      <button className="editor-row add" aria-expanded={adding === 'place'} onClick={() => setAdding(adding === 'place' ? null : 'place')}>
        <Plus size={17} /> At a place
      </button>
      {adding === 'place' && (
        <PlaceChooser
          onPick={(place, trigger) => {
            if (!task.place_reminders.some((r) => r.place_id === place.id && r.trigger === trigger)) {
              onChange({ place_reminders: [...task.place_reminders, { place_id: place.id, name: place.name, trigger }] });
            }
            setAdding(null);
          }}
        />
      )}
      <div className="editor-how">
        <span>Remind me with</span>
        <div className="seg" role="group" aria-label="Remind me with">
          <button className={alarm ? '' : 'on'} aria-pressed={!alarm} onClick={() => onChange({ alert_mode: 'notification', speak_title: false })}>
            <Bell size={15} /> Notification
          </button>
          <button className={alarm ? 'on' : ''} aria-pressed={alarm} onClick={() => onChange({ alert_mode: 'alarm' })}>
            <AlarmClock size={15} /> Alarm
          </button>
        </div>
      </div>
      {alarm && (
        <label className="editor-switch">
          Read the task aloud
          <input type="checkbox" role="switch" checked={task.speak_title} onChange={(e) => onChange({ speak_title: e.target.checked })} />
        </label>
      )}
      <p className="editor-note">Reminders appear in the ToDoz apps, not in the browser. Place reminders need the Android app.</p>
    </Editor>
  );
}

function PlaceChooser({ onPick }: { onPick: (place: Place, trigger: 'enter' | 'exit') => void }) {
  const { error } = useToast();
  const [trigger, setTrigger] = useState<'enter' | 'exit'>('enter');
  const [places, setPlaces] = useState<Place[] | null>(null);
  const [making, setMaking] = useState(false);
  const [name, setName] = useState('');
  const [url, setUrl] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let alive = true;
    api
      .places()
      .then((p) => alive && setPlaces(p))
      .catch(() => alive && setPlaces([]));
    return () => {
      alive = false;
    };
  }, []);

  async function save() {
    if (busy || !name.trim() || !url.trim()) return;
    setBusy(true);
    try {
      onPick(await api.createPlace(name.trim(), url.trim()), trigger);
    } catch (e) {
      setBusy(false);
      error(e instanceof Error ? e.message : 'Could not save the place.');
    }
  }

  return (
    <div className="editor-open">
      <div className="seg" role="group" aria-label="When">
        <button className={trigger === 'enter' ? 'on' : ''} aria-pressed={trigger === 'enter'} onClick={() => setTrigger('enter')}>
          When I arrive
        </button>
        <button className={trigger === 'exit' ? 'on' : ''} aria-pressed={trigger === 'exit'} onClick={() => setTrigger('exit')}>
          When I leave
        </button>
      </div>
      <div className="menu-list">
        {places?.map((p) => (
          <button key={p.id} className="menu-item" onClick={() => onPick(p, trigger)}>
            <MapPin size={15} /> {p.name}
          </button>
        ))}
      </div>
      {making || places?.length === 0 ? (
        <form
          className="place-form"
          onSubmit={(e) => {
            e.preventDefault();
            void save();
          }}
        >
          <input className="menu-input" placeholder="Name of the place" aria-label="Name of the place" maxLength={200} value={name} onChange={(e) => setName(e.target.value)} />
          <input className="menu-input" placeholder="Full Google Maps link" aria-label="Full Google Maps link" value={url} onChange={(e) => setUrl(e.target.value)} />
          <button className="btn btn-sm btn-primary" disabled={busy || !name.trim() || !url.trim()}>
            Save place
          </button>
        </form>
      ) : (
        places && (
          <button className="menu-item" onClick={() => setMaking(true)}>
            <Plus size={15} /> New place
          </button>
        )
      )}
    </div>
  );
}

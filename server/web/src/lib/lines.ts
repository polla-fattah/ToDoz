import type { PlaceReminder, Task } from '../types';
import { clock, dayLabel, reminderText } from './dates';

/** "45m", "1h 30m", "2d": the same words as the apps. */
export function durationText(minutes: number): string {
  if (minutes >= 1440 && minutes % 1440 === 0) return `${minutes / 1440}d`;
  if (minutes < 60) return `${minutes}m`;
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return m ? `${h}h ${m}m` : `${h}h`;
}

/** What one line of the task page says: the main words, then smaller ones under them. Empty when nothing is set. */
export interface Line {
  /** The part that carries the colour of the date. */
  date?: string;
  main: string;
  more: string[];
}

export function whenLine(task: Pick<Task, 'due' | 'deadline' | 'duration_minutes'>, use24h: boolean, today?: string): Line {
  const { due, deadline, duration_minutes: takes } = task;
  const more: string[] = [];
  if (due?.recurrence) more.push(`Repeats ${due.recurrence}`);
  if (deadline) more.push(`Deadline ${dayLabel(deadline, today)}`);
  if (due) {
    const date = dayLabel(due.date, today) + (due.time ? `, ${clock(due.time, use24h)}` : '');
    return { date, main: takes ? ` for ${durationText(takes)}` : '', more };
  }
  if (takes) more.unshift(`Takes ${durationText(takes)}`);
  return { main: more.shift() ?? '', more };
}

export const placeText = (r: PlaceReminder) => `When I ${r.trigger === 'enter' ? 'arrive at' : 'leave'} ${r.name}`;

export const capital = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);

export function remindLine(task: Pick<Task, 'reminders' | 'place_reminders' | 'alert_mode' | 'speak_title'>, use24h: boolean): Line {
  const all = [...task.reminders.map((r) => capital(reminderText(r, use24h))), ...task.place_reminders.map(placeText)];
  if (task.alert_mode === 'alarm') all.push(task.speak_title ? 'Rings as an alarm, read aloud' : 'Rings as an alarm');
  return { main: all[0] ?? '', more: all.slice(1) };
}

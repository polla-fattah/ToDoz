import { describe, expect, it } from 'vitest';
import { durationText, remindLine, whenLine } from './lines';

const today = '2026-10-19';
const nothing = { due: null, deadline: null, duration_minutes: null };
const quiet = { reminders: [], place_reminders: [], alert_mode: 'notification' as const, speak_title: false };

describe('the lines of the task page', () => {
  it('says how long a task takes like the apps do', () => {
    expect([15, 60, 90, 1440, 1500].map(durationText)).toEqual(['15m', '1h', '1h 30m', '1d', '25h']);
  });

  it('sums up the date, the length, the repeat and the deadline', () => {
    expect(whenLine(nothing, true, today)).toEqual({ main: '', more: [] });
    expect(whenLine({ due: { date: today, time: '16:00', recurrence: 'every day' }, deadline: '2026-10-20', duration_minutes: 90 }, false, today)).toEqual({
      date: 'Today, 4:00 PM',
      main: ' for 1h 30m',
      more: ['Repeats every day', 'Deadline Tomorrow'],
    });
    expect(whenLine({ ...nothing, deadline: today }, true, today)).toEqual({ main: 'Deadline Today', more: [] });
    expect(whenLine({ ...nothing, deadline: today, duration_minutes: 30 }, true, today)).toEqual({ main: 'Takes 30m', more: ['Deadline Today'] });
  });

  it('sums up the reminders and how they ring', () => {
    expect(remindLine(quiet, true)).toEqual({ main: '', more: [] });
    expect(
      remindLine({ reminders: ['30m', '14:00'], place_reminders: [{ place_id: 'x', name: 'Office', trigger: 'exit' }], alert_mode: 'alarm', speak_title: true }, false),
    ).toEqual({ main: '30 minutes before', more: ['At 2:00 PM', 'When I leave Office', 'Rings as an alarm, read aloud'] });
  });
});

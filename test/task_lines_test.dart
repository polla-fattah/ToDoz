import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/ui/task_lines.dart';
import 'package:taskflow_core/location.dart' show LocationTrigger;
import 'package:taskflow_core/reminder.dart';

/// The words on the lines of the task page. server/web/src/lib/lines.test.ts checks the same for the web app.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final now = DateTime(2026, 10, 19, 9);
  late AppDatabase db;
  late Repo repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, clock: () => now);
    await db.ensureInbox();
  });
  tearDown(() => db.close());

  List<String> parts(LineText t) => [t.date, t.main, ...t.more];
  Future<LineText> when(String id) async => whenText((await repo.getTask(id))!, now, use24h: false);

  test('sums up the date, the length, the repeat and the deadline', () async {
    final id = await repo.addTask(title: 'x', dueDate: '2026-10-19', dueTime: '16:00', recurrence: 'every day', deadline: '2026-10-20', durationMinutes: 90);
    expect(parts(await when(id)), ['Today, 4:00 PM', ' for 1h 30m', 'Repeats every day', 'Deadline Tomorrow']);
    expect((await when(await repo.addTask(title: 'x'))).isEmpty, isTrue);
    expect(parts(await when(await repo.addTask(title: 'x', deadline: '2026-10-19', durationMinutes: 30))), ['', 'Takes 30m', 'Deadline Today']);
  });

  test('sums up the reminders and how they ring', () async {
    final id = await repo.addTask(title: 'x', dueDate: '2026-10-19', dueTime: '16:00');
    final office = await repo.createPlace(name: 'Office', latitude: 36.19, longitude: 44.01);
    Future<LineText> text() async => remindText((await repo.getTask(id))!, await repo.watchReminders(id).first, await repo.watchLocationReminders(id).first,
        await repo.watchPlaces().first, use24h: false, autoMinutes: 30);
    expect(parts(await text()), ['', '30 minutes before (automatic)']);
    await repo.addReminder(id, const ReminderSpec.at(14 * 60));
    await repo.addLocationReminder(id, office, LocationTrigger.leave);
    await repo.setAlert(id, const TaskAlert(mode: AlertMode.alarm, speakTitle: true));
    expect(parts(await text()), ['', 'At 2:00 PM', 'When I leave Office', 'Rings as an alarm, read aloud']);
  });
}

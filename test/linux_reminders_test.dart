import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/platform/linux_reminders.dart';

QueuedNotification n(int id, DateTime at, {String title = 'Task', bool digest = false}) =>
    QueuedNotification(id: id, at: at, title: title, body: 'Due', taskId: digest ? null : 't$id', digest: digest);

void main() {
  markShownTests();
  final t0 = DateTime(2026, 12, 19, 10, 0);

  test('nothing is due before its time, and it is due at its time, once', () {
    final q = ReminderQueue()..replace([n(1, t0)]);
    expect(q.takeDue(t0.subtract(const Duration(seconds: 1))), isEmpty);
    expect(q.takeDue(t0).map((e) => e.id), [1]);
    expect(q.takeDue(t0.add(const Duration(seconds: 30))), isEmpty);
  });

  test('rebuilding the schedule never brings back one that was already shown', () {
    final q = ReminderQueue()..replace([n(1, t0), n(2, t0.add(const Duration(hours: 1)))]);
    q.takeDue(t0);
    q.replace([n(1, t0), n(2, t0.add(const Duration(hours: 1)))]); // the same plan, built again
    expect(q.takeDue(t0.add(const Duration(minutes: 1))), isEmpty);
    expect(q.waiting, 1);
    expect(q.takeDue(t0.add(const Duration(hours: 1))).map((e) => e.id), [2]);
  });

  test('a reminder that is removed before it is due does not show', () {
    final q = ReminderQueue()..replace([n(1, t0), n(2, t0)]);
    q.replace([n(2, t0)]);
    expect(q.takeDue(t0).map((e) => e.id), [2]);
  });

  test('a changed time is a new reminder', () {
    final q = ReminderQueue()..replace([n(1, t0)]);
    q.takeDue(t0);
    q.replace([n(1, t0.add(const Duration(hours: 2)))]);
    expect(q.takeDue(t0.add(const Duration(hours: 2))).map((e) => e.id), [1]);
  });

  test('a little late still shows (the tick runs every half minute)', () {
    final q = ReminderQueue()..replace([n(1, t0)]);
    expect(q.takeDue(t0.add(const Duration(seconds: 45))).map((e) => e.id), [1]);
  });

  test('more than two minutes late is skipped, and is not shown later either', () {
    final q = ReminderQueue()..replace([n(1, t0)]);
    expect(q.takeDue(t0.add(const Duration(minutes: 5))), isEmpty);
    expect(q.waiting, 0);
    q.replace([n(1, t0)]);
    expect(q.takeDue(t0.add(const Duration(minutes: 6))), isEmpty);
  });

  test('the next time and the order: soonest first', () {
    final q = ReminderQueue()..replace([n(2, t0.add(const Duration(hours: 2))), n(1, t0.add(const Duration(hours: 1)))]);
    expect(q.next, t0.add(const Duration(hours: 1)));
    expect(q.takeDue(t0.add(const Duration(hours: 3, minutes: 1))), isEmpty); // both are more than 2 minutes late
    final q2 = ReminderQueue()..replace([n(2, t0), n(1, t0.subtract(const Duration(seconds: 20)))]);
    expect(q2.takeDue(t0).map((e) => e.id), [1, 2]);
    expect(ReminderQueue().next, isNull);
  });

  test('the same reminder at two different times (a repeating one) is two reminders', () {
    final q = ReminderQueue()..replace([n(1, t0), n(1, t0.add(const Duration(days: 1)))]);
    expect(q.takeDue(t0).length, 1);
    expect(q.takeDue(t0.add(const Duration(days: 1))).length, 1);
  });

  test('old records of shown reminders are forgotten after a day', () {
    final q = ReminderQueue()..replace([n(1, t0)]);
    q.takeDue(t0);
    expect(q.remembered, 1);
    q.takeDue(t0.add(const Duration(days: 2)));
    expect(q.remembered, 0);
  });
}

void markShownTests() {
  final t0 = DateTime(2026, 12, 19, 10, 0);
  test('a reminder the closed-app helper already showed is not shown again', () {
    final item = QueuedNotification(id: 1, at: t0, title: 'T', body: 'b', taskId: 't1');
    final q = ReminderQueue()..markShown(item.key);
    q.replace([item]);
    expect(q.takeDue(t0), isEmpty);
    expect(q.waiting, 0);
  });
}

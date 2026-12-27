/// One notification that ToDoz has to show by itself (Linux cannot schedule one for later).
class QueuedNotification {
  const QueuedNotification({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
    this.taskId,
    this.digest = false,
    this.alarm = false,
  });

  final int id;
  final DateTime at;
  final String title;
  final String body;

  /// The task a reminder is about (a tap opens it, the buttons act on it). Null for the daily digest.
  final String? taskId;
  final bool digest;

  /// An alarm reminder: it stays on screen until it is answered.
  final bool alarm;

  /// The same reminder at the same moment: used to be sure it is shown once.
  String get key => '$id@${at.millisecondsSinceEpoch}';
}

/// The reminders that are waiting for their time, and a record of those already shown.
///
/// The schedule is rebuilt from the database after almost any change, so the queue must not forget that a
/// reminder was shown a moment ago (it would show again) nor lose one that fell due between two rebuilds.
/// Pure Dart with no clock of its own: the caller passes the time in.
class ReminderQueue {
  ReminderQueue({this.grace = const Duration(minutes: 2)});

  /// A reminder later than this when it is looked at (the computer was asleep, the app was closed) is skipped
  /// instead of shown as if it were new.
  final Duration grace;

  List<QueuedNotification> _waiting = [];
  final Map<String, DateTime> _done = {};

  int get waiting => _waiting.length;
  int get remembered => _done.length;

  /// When the next waiting reminder is due, or null.
  DateTime? get next => _waiting.isEmpty ? null : _waiting.first.at;

  /// Records that a reminder was already shown by someone else (the helper that runs while ToDoz is closed), so
  /// it is not shown again. [key] is a [QueuedNotification.key].
  void markShown(String key) {
    final ms = int.tryParse(key.split('@').last);
    if (ms == null) return;
    _done[key] = DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Replaces everything waiting with [items], leaving out any that were already shown.
  void replace(Iterable<QueuedNotification> items) {
    _waiting = [
      for (final i in items)
        if (!_done.containsKey(i.key)) i,
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  /// The reminders whose time has come at [now], soonest first. Each is returned once. Ones more than [grace]
  /// late are dropped without being returned.
  List<QueuedNotification> takeDue(DateTime now) {
    final due = <QueuedNotification>[];
    final keep = <QueuedNotification>[];
    for (final i in _waiting) {
      if (i.at.isAfter(now)) {
        keep.add(i);
        continue;
      }
      _done[i.key] = i.at;
      if (!i.at.isBefore(now.subtract(grace))) due.add(i);
    }
    _waiting = keep;
    final forget = now.subtract(const Duration(days: 1));
    _done.removeWhere((_, at) => at.isBefore(forget));
    return due;
  }
}

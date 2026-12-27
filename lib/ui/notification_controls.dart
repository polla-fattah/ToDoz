/// What the phone allows for reminders that ring like an alarm clock.
class AlarmReadiness {
  const AlarmReadiness({this.notifications = true, this.exact = true, this.fullScreen = true, this.audible = true});

  final bool notifications;

  /// Without exact alarms a reminder can ring some minutes late.
  final bool exact;

  /// The alarm screen may open over the lock screen. Without it the alarm still rings, with a notification.
  final bool fullScreen;

  /// The phone's alarm volume is not at zero.
  final bool audible;

  /// The one thing to put right first, or null when alarms can ring as they should.
  String? get problem {
    if (!notifications) return 'Notifications are off for ToDoz, so alarms cannot be shown.';
    if (!exact) return 'Exact alarms are not allowed, so an alarm may ring some minutes late.';
    if (!fullScreen) return 'Alarms ring, but ToDoz may not open the alarm screen over the lock screen.';
    if (!audible) return 'The alarm volume of this phone is at zero, so alarms make no sound.';
    return null;
  }
}

/// What the settings screen needs from the notification layer, kept apart
/// from the plugin so screens and tests do not depend on it.
abstract class NotificationControls {
  /// False on platforms without reminder support (everything but Android and Windows for now).
  bool get supported;

  /// Asks for the notification and exact-alarm permissions; true if reminders can fire on time.
  Future<bool> requestPermissions();

  Future<({bool notifications, bool exact})> permissionStatus();

  /// What stands in the way of reminders that ring, or null where there is no phone alarm (Windows and Linux show an
  /// urgent notification instead, which needs nothing extra).
  Future<AlarmReadiness?> alarmReadiness() async => null;

  /// Opens the phone's page where the alarm screen over the lock screen is allowed (Android 14 and newer).
  Future<void> openFullScreenSettings() async {}

  /// Rings a sample alarm now, reading its title aloud if [speak].
  Future<void> testAlarm({bool speak = false}) async {}

  /// Linux only: whether reminders can also be shown while ToDoz is closed (needs systemd).
  bool get backgroundAvailable => false;

  Future<bool> backgroundOn() async => false;

  /// Switches the closed-app reminders on or off; true if they are running afterwards.
  Future<bool> setBackground(bool on) async => false;
}

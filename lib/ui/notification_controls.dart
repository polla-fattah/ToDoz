/// What the settings screen needs from the notification layer, kept apart
/// from the plugin so screens and tests do not depend on it.
abstract class NotificationControls {
  /// False on platforms without reminder support (everything but Android and Windows for now).
  bool get supported;

  /// Asks for the notification and exact-alarm permissions; true if reminders can fire on time.
  Future<bool> requestPermissions();

  Future<({bool notifications, bool exact})> permissionStatus();

  /// Linux only: whether reminders can also be shown while ToDoz is closed (needs systemd).
  bool get backgroundAvailable => false;

  Future<bool> backgroundOn() async => false;

  /// Switches the closed-app reminders on or off; true if they are running afterwards.
  Future<bool> setBackground(bool on) async => false;
}

// The list behind the search box in Settings: every setting, the group it sits in and the words people
// would type to find it. Plain data, so it can be tested without a screen.
//
// Adding a setting? Add a line here too. A test fails when a setting on the Settings screen has no entry.

/// A screen a result can open instead of scrolling to a setting.
enum SettingsPage { widget, progress, places, sync, integrations, help }

/// Settings that only exist on some devices or in some states; the screen hides the entry when it does not apply.
enum SettingsNeeds { none, widgetSupport, karma, notifications, phoneAlarms, linuxBackground }

class SettingsEntry {
  const SettingsEntry({
    required this.id,
    required this.title,
    required this.group,
    required this.words,
    this.anchor,
    this.page,
    this.needs = SettingsNeeds.none,
  }) : assert((anchor == null) != (page == null), 'exactly one of anchor or page');

  final String id;
  final String title;
  final String group;

  /// Other words that should find it ("pin" for App lock).
  final String words;

  /// Scroll to the setting with this anchor on the Settings screen...
  final String? anchor;

  /// ...or open this screen.
  final SettingsPage? page;
  final SettingsNeeds needs;
}

const settingsEntries = <SettingsEntry>[
  SettingsEntry(id: 'appearance', title: 'Theme', group: 'Appearance', anchor: 'appearance', words: 'dark light mode system night colour color appearance look'),
  SettingsEntry(id: 'widget', title: 'Home-screen widget', group: 'Appearance', page: SettingsPage.widget, needs: SettingsNeeds.widgetSupport, words: 'home screen widget colour transparency text size android'),
  SettingsEntry(id: 'karma', title: 'Karma, streaks and goals', group: 'Goals and Karma', anchor: 'karma', words: 'points score streak goal celebrate productivity'),
  SettingsEntry(id: 'goals', title: 'Daily and weekly goal', group: 'Goals and Karma', page: SettingsPage.progress, needs: SettingsNeeds.karma, words: 'goal target tasks per day week'),
  SettingsEntry(id: 'use24h', title: '24-hour clock', group: 'Time and dates', anchor: 'use24h', words: 'time format 12 hour am pm clock'),
  SettingsEntry(id: 'weekstart', title: 'Week starts on', group: 'Time and dates', anchor: 'weekstart', words: 'monday sunday saturday first day calendar'),
  SettingsEntry(id: 'autoreminder', title: 'Automatic reminder', group: 'Reminders', anchor: 'autoreminder', words: 'remind notification due before alert'),
  SettingsEntry(id: 'digest', title: 'Daily digest', group: 'Reminders', anchor: 'digest', words: 'morning summary notification what is due reminder'),
  SettingsEntry(id: 'places', title: 'Places', group: 'Reminders', page: SettingsPage.places, words: 'location map arrive leave home work reminder'),
  SettingsEntry(id: 'permission', title: 'Notification permission', group: 'Reminders', anchor: 'permission', needs: SettingsNeeds.notifications, words: 'allow notifications alerts exact alarms battery'),
  SettingsEntry(id: 'alarms', title: 'Alarm reminders', group: 'Reminders', anchor: 'alarms', needs: SettingsNeeds.phoneAlarms, words: 'ring alarm loud sound vibrate full screen lock test speak read aloud'),
  SettingsEntry(id: 'background', title: 'Show reminders when ToDoz is closed', group: 'Reminders', anchor: 'background', needs: SettingsNeeds.linuxBackground, words: 'linux background closed timer'),
  SettingsEntry(id: 'sync', title: 'Sync', group: 'Sync', page: SettingsPage.sync, words: 'server pair device sign in account phone computer keep in step code invite'),
  SettingsEntry(id: 'applock', title: 'App lock', group: 'Security', anchor: 'applock', words: 'pin fingerprint face password security lock privacy unlock'),
  SettingsEntry(id: 'integrations', title: 'Calendar and integrations', group: 'Security', page: SettingsPage.integrations, words: 'google calendar link ics feed webhook outlook'),
  SettingsEntry(id: 'ai', title: 'Connect an AI assistant', group: 'Security', page: SettingsPage.integrations, words: 'ai claude gemini chatgpt assistant link mcp'),
  SettingsEntry(id: 'api', title: 'API access', group: 'Security', page: SettingsPage.integrations, words: 'api key token developer script'),
  SettingsEntry(id: 'autobackup', title: 'Automatic daily backup', group: 'Backup', anchor: 'autobackup', words: 'backup folder copies keep schedule'),
  SettingsEntry(id: 'export', title: 'Export backup', group: 'Backup', anchor: 'export', words: 'save json file copy backup download'),
  SettingsEntry(id: 'restore', title: 'Restore from backup', group: 'Backup', anchor: 'restore', words: 'import backup taskflow json replace'),
  SettingsEntry(id: 'storage', title: 'Free up space', group: 'Your data', anchor: 'storage', words: 'clean up unused files attachments storage size'),
  SettingsEntry(id: 'delete', title: 'Delete all my data', group: 'Your data', anchor: 'delete', words: 'erase remove reset account wipe'),
  SettingsEntry(id: 'help', title: 'Quick Add, repeats and filters', group: 'Help', page: SettingsPage.help, words: 'help guide how to natural language syntax'),
  SettingsEntry(id: 'version', title: 'Version', group: 'About', anchor: 'version', words: 'about build update'),
];

List<String> _tokens(String text) => RegExp(r'[a-z0-9]+').allMatches(text.toLowerCase()).map((m) => m.group(0)!).toList();

/// The entries that match every word typed, each word matching the start of a word in the name, group or extra words.
/// Matches in the name come first, then the rest in list order.
List<SettingsEntry> searchSettings(String query, {Iterable<SettingsEntry> from = settingsEntries}) {
  final words = _tokens(query);
  if (words.isEmpty) return const [];
  final named = <SettingsEntry>[];
  final other = <SettingsEntry>[];
  for (final e in from) {
    final inName = _tokens(e.title);
    final inAll = [...inName, ..._tokens(e.group), ..._tokens(e.words)];
    if (!words.every((w) => inAll.any((t) => t.startsWith(w)))) continue;
    (words.every((w) => inName.any((t) => t.startsWith(w))) ? named : other).add(e);
  }
  return [...named, ...other];
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:taskflow_core/backup.dart';
import 'package:taskflow_core/date_parser.dart';
import 'package:taskflow_core/reminder.dart' show ReminderSpec;
import '../data/repository.dart';
import 'alert_controls.dart';
import 'catalog.dart';
import 'places_screen.dart';
import '../platform/auto_backup.dart';
import '../security/app_lock.dart';
import 'common.dart';
import 'integrations_screen.dart';
import 'lock_screen.dart';
import '../platform/attachment_store.dart';
import 'attachments_ui.dart' show formatBytes;
import 'progress_screen.dart';
import 'settings_search.dart';
import 'sync_screen.dart';
import '../sync/sync_service.dart' show SyncState;
import 'help_screen.dart';
import 'widget_settings_screen.dart';
import '../platform/today_widget.dart' show TodayWidget;
import 'when_dialogs.dart' show pickTimeMinutes;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _search = TextEditingController();
  final _anchors = <String, GlobalKey>{};
  String? _lit; // the setting just jumped to, lit up for a moment
  Timer? _fade;

  @override
  void dispose() {
    _fade?.cancel();
    _search.dispose();
    super.dispose();
  }

  bool get _searching => _search.text.trim().isNotEmpty;

  /// Marks a setting so a search result can scroll to it and light it up.
  Widget _anchor(String id, Widget child) {
    final lit = _lit == id;
    return KeyedSubtree(
      key: _anchors.putIfAbsent(id, GlobalKey.new),
      child: Stack(
        key: Key('settings-anchor-$id'),
        children: [
          child,
          // Drawn on top and see-through, so the tile underneath keeps its tap effect.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                key: Key('settings-glow-$id'),
                decoration: BoxDecoration(color: lit ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.18) : Colors.transparent),
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _applies(SettingsEntry e, Catalog c) => switch (e.needs) {
        SettingsNeeds.none => true,
        SettingsNeeds.widgetSupport => TodayWidget.supported,
        SettingsNeeds.karma => c.karmaEnabled,
        SettingsNeeds.notifications => c.notifications?.supported ?? false,
        SettingsNeeds.phoneAlarms => Platform.isAndroid && (c.notifications?.supported ?? false),
        SettingsNeeds.linuxBackground => Platform.isLinux && (c.notifications?.backgroundAvailable ?? false),
      };

  Widget _pageFor(SettingsPage page) => switch (page) {
        SettingsPage.widget => const WidgetSettingsScreen(),
        SettingsPage.progress => const ProgressScreen(),
        SettingsPage.places => const PlacesScreen(),
        SettingsPage.sync => const SyncScreen(),
        SettingsPage.integrations => const IntegrationsScreen(),
        SettingsPage.help => const HelpScreen(),
      };

  void _go(SettingsEntry e) {
    final page = e.page;
    if (page != null) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _pageFor(page)));
      return;
    }
    final id = e.anchor!;
    _search.clear();
    setState(() => _lit = id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _anchors[id]?.currentContext;
      if (target != null) Scrollable.ensureVisible(target, alignment: 0.15, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
    _fade?.cancel();
    _fade = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _lit = null);
    });
  }

  Widget _results(Catalog catalog) {
    final found = searchSettings(_search.text).where((e) => _applies(e, catalog)).toList();
    if (found.isEmpty) {
      return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Nothing found for "${_search.text.trim()}". Try another word, like "backup" or "pin".', textAlign: TextAlign.center)));
    }
    return ListView(children: [
      for (final e in found)
        ListTile(
          key: Key('settings-result-${e.id}'),
          leading: Icon(e.page != null ? Icons.open_in_new : Icons.subdirectory_arrow_right),
          title: Text(e.title),
          subtitle: Text(e.group),
          onTap: () => _go(e),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final catalog = AppScope.of(context);
    final repo = catalog.repo;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            key: const Key('settings-search'),
            controller: _search,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Search settings',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searching
                  ? IconButton(tooltip: 'Clear', icon: const Icon(Icons.close), onPressed: () => setState(_search.clear))
                  : null,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28)),
            ),
          ),
        ),
        Expanded(
            child: Stack(fit: StackFit.expand, children: [
          Offstage(
              offstage: _searching,
              child: SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const _Heading('Appearance'),
        _anchor('appearance', Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<ThemeMode>(
            segments: const [
              ButtonSegment(value: ThemeMode.system, label: Text('System'), icon: Icon(Icons.brightness_auto)),
              ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode)),
              ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode)),
            ],
            selected: {catalog.themeMode},
            onSelectionChanged: (s) => repo.setSetting('themeMode', switch (s.first) {
              ThemeMode.dark => 'dark',
              ThemeMode.light => 'light',
              ThemeMode.system => 'system',
            }),
          ),
        )),
        if (TodayWidget.supported)
          ListTile(
            leading: const Icon(Icons.widgets_outlined),
            title: const Text('Home-screen widget'),
            subtitle: const Text('Colour, transparency, text size and what it lists'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const WidgetSettingsScreen())),
          ),
        const _Heading('Goals and Karma'),
        _anchor('karma', SwitchListTile(
          title: const Text('Karma, streaks and goals'),
          subtitle: const Text('Turn off to hide the goal bar, the Productivity page and celebrations.'),
          value: catalog.karmaEnabled,
          onChanged: (v) => repo.setSetting('karma.enabled', '$v'),
        )),
        if (catalog.karmaEnabled)
          ListTile(
            title: Text(catalog.dailyGoal == 0 ? 'Daily goal: off' : 'Daily goal: ${catalog.dailyGoal} tasks'),
            subtitle: Text(catalog.weeklyGoal == 0 ? 'Weekly goal: off' : 'Weekly goal: ${catalog.weeklyGoal} tasks'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ProgressScreen())),
          ),
        const _Heading('Time and dates'),
        _anchor('use24h', SwitchListTile(
          title: const Text('24-hour clock'),
          value: catalog.use24h,
          onChanged: (v) => repo.setSetting('use24h', '$v'),
        )),
        _anchor('weekstart', ListTile(
          title: const Text('Week starts on'),
          subtitle: Text(const ['', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][catalog.weekStart]),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final picked = await pickFromList<int>(
              context,
              'Week starts on',
              const [(1, 'Monday'), (6, 'Saturday'), (7, 'Sunday')],
              selected: catalog.weekStart,
            );
            if (picked != null) await repo.setSetting('weekStart', '$picked');
          },
        )),
        const _Heading('Reminders'),
        _anchor('autoreminder', ListTile(
          title: const Text('Automatic reminder'),
          subtitle: Text(catalog.autoReminderMinutes == null
              ? 'Off'
              : '${ReminderSpec.before(catalog.autoReminderMinutes!).describe()} a task with a due time'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final picked = await pickFromList<String>(
              context,
              'Automatic reminder',
              const [('off', 'Off'), ('0', 'When due'), ('10', '10 minutes before'), ('30', '30 minutes before'), ('60', '1 hour before')],
              selected: catalog.autoReminderMinutes?.toString() ?? 'off',
            );
            if (picked != null) await repo.setSetting('autoReminder', picked);
          },
        )),
        _anchor('digest', SwitchListTile(
          title: const Text('Daily digest'),
          subtitle: Text(catalog.digestMinutes == null
              ? 'A morning summary of what is due'
              : 'Every day at ${formatTime(catalog.digestMinutes!, use24h: catalog.use24h)}'),
          value: catalog.digestMinutes != null,
          onChanged: (v) async {
            if (!v) {
              await repo.setSetting('digestTime', 'off');
              return;
            }
            final m = await pickTimeMinutes(context, initial: 8 * 60);
            if (m != null) await repo.setSetting('digestTime', formatTime(m));
          },
        )),
        if (catalog.digestMinutes != null)
          ListTile(
            title: const Text('Digest time'),
            trailing: Text(formatTime(catalog.digestMinutes!, use24h: catalog.use24h)),
            onTap: () async {
              final m = await pickTimeMinutes(context, initial: catalog.digestMinutes);
              if (m != null) await repo.setSetting('digestTime', formatTime(m));
            },
          ),
        ListTile(
          leading: const Icon(Icons.place_outlined),
          title: const Text('Places'),
          subtitle: const Text('Where location reminders fire: "when I arrive at Work"'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PlacesScreen())),
        ),
        if (catalog.notifications?.supported ?? false) _anchor('permission', const _PermissionTile()),
        if (catalog.notifications?.supported ?? false) _anchor('alarms', const AlarmTile()),
        if (Platform.isLinux && (catalog.notifications?.backgroundAvailable ?? false)) _anchor('background', const _BackgroundTile()),
        if (!(catalog.notifications?.supported ?? false))
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('Reminders are available on Android and Windows'),
            subtitle: Text('This device cannot show them yet.'),
          ),
        const _Heading('Sync'),
        Builder(builder: (context) {
          final sync = catalog.sync;
          final status = sync == null
              ? 'Not available'
              : switch (sync.state) {
                  SyncState.unpaired => 'Keep your devices in step through your own server',
                  SyncState.syncing => 'Syncing…',
                  SyncState.idle => 'Signed in as ${sync.userName ?? ''}${sync.pendingChanges > 0 ? ' · ${sync.pendingChanges} changes waiting' : ' · up to date'}',
                  SyncState.error => 'Could not sync: ${sync.lastError ?? ''}',
                  SyncState.signedOut => 'This device was signed out by the server',
                };
          return ListTile(
            leading: Icon(sync?.state == SyncState.error || sync?.state == SyncState.signedOut ? Icons.cloud_off_outlined : Icons.cloud_sync_outlined),
            title: Text(sync?.paired == true ? 'Sync' : 'Set up sync'),
            subtitle: Text(status),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncScreen())),
          );
        }),
        const _Heading('Security'),
        _anchor('applock', const _AppLockTiles()),
        ListTile(
          leading: const Icon(Icons.event_available_outlined),
          title: const Text('Calendar and integrations'),
          subtitle: const Text('Google Calendar, a calendar link, API access and webhooks'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const IntegrationsScreen())),
        ),
        const _Heading('Backup'),
        _anchor('autobackup', const _AutoBackupTiles()),
        _anchor('export', ListTile(
          leading: const Icon(Icons.upload_file_outlined),
          title: const Text('Export backup'),
          subtitle: const Text('Saves everything to a JSON file you choose.'),
          onTap: () => _export(context),
        )),
        _anchor('restore', ListTile(
          leading: const Icon(Icons.download_outlined),
          title: const Text('Restore from backup'),
          subtitle: const Text('Works with ToDoz (TaskFlow 2.0) backups and TaskFlow 1.0 backups.'),
          onTap: () => _restore(context),
        )),
        const _Heading('Your data'),
        _anchor('storage', const _StorageTiles()),
        _anchor('delete', ListTile(
          leading: Icon(Icons.delete_forever_outlined, color: Theme.of(context).colorScheme.error),
          title: Text('Delete all my data', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          subtitle: const Text('Removes every task and setting from this device (and the server, if you choose).'),
          onTap: () => _deleteEverything(context),
        )),
        const _Heading('Help'),
        ListTile(
          leading: const Icon(Icons.help_outline),
          title: const Text('Quick Add, repeats and filters'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HelpScreen())),
        ),
        const _Heading('About'),
        _anchor('version', const _VersionTile()),
        const ListTile(
          title: Text('ToDoz'),
          subtitle: Text(
            'Your tasks are stored on this device. Export a backup before uninstalling or changing phones. '
            'No analytics or ads. Sync is optional and goes only to a server you run; family sharing arrives in a later release.',
          ),
        ),
      ]))),
          if (_searching) Positioned.fill(child: _results(catalog)),
        ])),
      ]),
    );
  }

  /// FR-U6: erase this device (and optionally the server copy) after a typed confirmation.
  Future<void> _deleteEverything(BuildContext context) async {
    final catalog = AppScope.of(context);
    final sync = catalog.sync;
    final paired = sync?.paired ?? false;
    final c = TextEditingController();
    var alsoServer = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Delete all my data?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Every task, project, label, comment and setting on this device is erased. This cannot be undone. Export a backup first if you might want it.'),
            if (paired)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: alsoServer,
                onChanged: (v) => set(() => alsoServer = v ?? false),
                title: const Text('Also delete my account and data on the server'),
                subtitle: const Text('Otherwise the server keeps its copy and this device is just unpaired.'),
              ),
            const SizedBox(height: 8),
            TextField(controller: c, decoration: const InputDecoration(labelText: 'Type DELETE EVERYTHING'), onChanged: (_) => set(() {})),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: c.text.trim() == 'DELETE EVERYTHING' ? () => Navigator.pop(ctx, true) : null, child: const Text('Delete')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      if (paired) {
        if (alsoServer) {
          await sync!.deleteServerData();
        } else {
          await sync!.unpair();
        }
      }
      await catalog.repo.deleteEverything();
      if (context.mounted) {
        showMessage(context, 'Everything on this device was deleted');
        Navigator.of(context).popUntil((r) => r.isFirst);
      }
    } catch (e) {
      if (context.mounted) showMessage(context, 'Could not delete: $e');
    }
  }

  Future<void> _export(BuildContext context) async {
    final repo = AppScope.repoOf(context);
    final bundle = await repo.exportBundle();
    final today = formatDate(dateOnly(repo.now));
    final bytes = utf8.encode(bundle.toJsonString());
    try {
      final saved = await FilePicker.saveFile(
        fileName: 'ToDoz-backup-$today.json',
        bytes: bytes,
        mimeType: 'application/json',
        dialogTitle: 'Save ToDoz backup',
      );
      if (context.mounted && saved != null) showMessage(context, 'Backup saved');
    } catch (_) {
      if (context.mounted) showMessage(context, 'Could not save the backup. Please try another location.');
    }
  }

  Future<void> _restore(BuildContext context) async {
    final repo = AppScope.repoOf(context);
    final String raw;
    try {
      final file = await FilePicker.pickFile(dialogTitle: 'Choose a ToDoz backup');
      if (file == null) return;
      if ((await file.length() ?? 0) > 50 * 1024 * 1024) throw const FormatException('too large');
      raw = utf8.decode(await file.readAsBytes());
    } catch (_) {
      if (context.mounted) showMessage(context, 'Could not read that file.');
      return;
    }
    final Bundle bundle;
    try {
      bundle = Bundle.parse(raw);
    } on FormatException {
      if (context.mounted) showMessage(context, 'Invalid backup. Existing tasks were kept.');
      return;
    }
    if (!context.mounted) return;
    final open = bundle.tasks.where((t) => t.completedAt == null).length;
    final done = bundle.tasks.length - open;
    final ok = await confirm(
      context,
      'Replace everything with this backup?',
      '${bundle.sourceVersion == 1 ? 'TaskFlow 1.0 backup' : 'ToDoz backup'}\n'
      '${bundle.projects.length} projects, $open open tasks, $done completed, ${bundle.comments.length} comments.\n\n'
      'Your current data is saved to a safety copy first.',
      action: 'Restore',
    );
    if (!ok || !context.mounted) return;
    try {
      await _snapshot(repo);
      await repo.replaceAll(bundle);
      if (context.mounted) {
        showMessage(context, 'Backup restored');
        Navigator.of(context).popUntil((r) => r.isFirst);
      }
    } catch (_) {
      if (context.mounted) showMessage(context, 'Restore failed. Your existing data was kept.');
    }
  }

  /// FR-X3: keep a copy of the current data before a restore replaces it.
  Future<void> _snapshot(Repo repo) async {
    final bundle = await repo.exportBundle();
    final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'TaskFlow', 'backups'));
    await dir.create(recursive: true);
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    await File(p.join(dir.path, 'pre-restore-$stamp.json')).writeAsString(bundle.toJsonString());
  }
}

/// How much room attachments take, with a clean-up (FR-C6).
class _StorageTiles extends StatefulWidget {
  const _StorageTiles();

  @override
  State<_StorageTiles> createState() => _StorageTilesState();
}

class _StorageTilesState extends State<_StorageTiles> {
  Future<StorageStats>? _stats;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stats = AppScope.of(context).attachments?.stats();
  }

  void _refresh() => setState(() {
        _stats = AppScope.of(context).attachments?.stats();
      });

  @override
  Widget build(BuildContext context) {
    final catalog = AppScope.of(context);
    final store = catalog.attachments;
    if (store == null) return const SizedBox.shrink();
    return FutureBuilder<StorageStats>(
      future: _stats,
      builder: (context, snap) {
        final s = snap.data;
        if (s == null) return const SizedBox.shrink();
        final canOffload = catalog.sync?.paired ?? false;
        return Column(children: [
          ListTile(
            leading: const Icon(Icons.attach_file),
            title: Text('Attachments: ${s.files} ${s.files == 1 ? 'file' : 'files'}, ${formatBytes(s.bytes)}'),
            subtitle: Text('${formatBytes(s.localBytes)} on this device${s.orphanBytes > 0 ? ', ${formatBytes(s.orphanBytes)} of it unused' : ''}'),
          ),
          if (s.orphanBytes > 0)
            ListTile(
              title: const Text('Clean up unused files'),
              subtitle: const Text('Removes files left behind by deleted comments.'),
              onTap: () async {
                final freed = await store.cleanUp();
                if (context.mounted) showMessage(context, 'Freed ${formatBytes(freed)}');
                _refresh();
              },
            ),
          if (canOffload && s.localBytes > 0)
            ListTile(
              title: const Text('Free up space on this device'),
              subtitle: const Text('Removes the local copy of files already on the server. They download again when you open them.'),
              onTap: () async {
                final freed = await store.offloadUploaded();
                if (context.mounted) showMessage(context, 'Freed ${formatBytes(freed)}');
                _refresh();
              },
            ),
        ]);
      },
    );
  }
}

/// App lock (FR-U4): PIN, optional fingerprint or face.
class _AppLockTiles extends StatelessWidget {
  const _AppLockTiles();

  @override
  Widget build(BuildContext context) {
    final lock = AppScope.of(context).lock;
    if (lock == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) {
        if (!lock.enabled) {
          return ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Turn on app lock'),
            subtitle: const Text('Ask for a PIN when the app opens or comes back after a minute away.'),
            onTap: () async {
              final pin = await askNewPin(context);
              if (pin == null) return;
              final bio = await lock.canUseBiometric();
              await lock.enable(pin, useBiometric: bio);
              if (context.mounted) showMessage(context, bio ? 'App lock is on. Fingerprint or face unlock is on too.' : 'App lock is on');
            },
          );
        }
        return Column(children: [
          ListTile(
            leading: const Icon(Icons.lock),
            title: const Text('App lock is on'),
            subtitle: const Text('Locks when the app opens and after a minute in the background.'),
            trailing: TextButton(onPressed: lock.lockNow, child: const Text('Lock now')),
          ),
          FutureBuilder<bool>(
            future: lock.canUseBiometric(),
            builder: (context, snap) => snap.data == true
                ? SwitchListTile(
                    title: const Text('Unlock with fingerprint or face'),
                    value: lock.biometricEnabled,
                    onChanged: (v) => lock.setBiometric(v),
                  )
                : const SizedBox.shrink(),
          ),
          ListTile(
            title: const Text('Change PIN'),
            onTap: () async {
              final old = await askPin(context, title: 'Enter your current PIN');
              if (old == null || !context.mounted) return;
              if (await lock.unlock(old) != UnlockResult.ok) {
                if (context.mounted) showMessage(context, 'That is not your PIN');
                return;
              }
              if (!context.mounted) return;
              final pin = await askNewPin(context, title: 'Choose a new PIN');
              if (pin != null) await lock.enable(pin, useBiometric: lock.biometricEnabled);
            },
          ),
          ListTile(
            title: const Text('Turn off app lock'),
            onTap: () async {
              final pin = await askPin(context);
              if (pin == null || !context.mounted) return;
              final ok = await lock.disable(pin);
              if (context.mounted) showMessage(context, ok ? 'App lock is off' : 'That is not your PIN');
            },
          ),
        ]);
      },
    );
  }
}

/// Daily automatic backups to a folder (FR-X2).
class _AutoBackupTiles extends StatefulWidget {
  const _AutoBackupTiles();

  @override
  State<_AutoBackupTiles> createState() => _AutoBackupTilesState();
}

class _AutoBackupTilesState extends State<_AutoBackupTiles> {
  Future<({bool on, String? folder, int keep, DateTime? last, String? error})> _load(AutoBackup b) async =>
      (on: await b.enabled, folder: await b.folder, keep: await b.keep, last: await b.lastRun, error: await b.lastError);

  @override
  Widget build(BuildContext context) {
    final catalog = AppScope.of(context);
    final b = catalog.autoBackup;
    if (b == null) return const SizedBox.shrink();
    final repo = catalog.repo;
    // Reload whenever one of the backup settings changes.
    return StreamBuilder<String?>(
      stream: repo.watchSetting('backup.last'),
      builder: (context, _) => StreamBuilder<String?>(
        stream: repo.watchSetting('backup.auto'),
        builder: (context, _) => FutureBuilder(
          future: _load(b),
          builder: (context, snap) {
            final s = snap.data;
            if (s == null) return const SizedBox.shrink();
            return Column(children: [
              SwitchListTile(
                title: const Text('Automatic daily backup'),
                subtitle: Text(s.last == null
                    ? 'Writes a backup file every day and keeps the newest ${s.keep}.'
                    : 'Last backup ${formatDate(dateOnly(s.last!))} at ${formatTime(s.last!.hour * 60 + s.last!.minute, use24h: catalog.use24h)}. Keeps the newest ${s.keep}.'),
                value: s.on,
                onChanged: (v) => repo.setSetting('backup.auto', '$v'),
              ),
              if (s.error != null && s.error!.isNotEmpty)
                ListTile(leading: Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error), title: Text(s.error!)),
              if (s.on) ...[
                ListTile(
                  title: const Text('Backup folder'),
                  subtitle: Text(s.folder == null || s.folder!.isEmpty ? 'Inside the app (lost if you uninstall it). Choose a folder you keep.' : s.folder!),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    try {
                      final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose where backups are saved');
                      if (dir == null) return;
                      await repo.setSetting('backup.folder', dir);
                      final file = await b.backupNow();
                      if (context.mounted) showMessage(context, file == null ? 'That folder cannot be written to. Pick another.' : 'Backup saved to that folder');
                    } catch (_) {
                      if (context.mounted) showMessage(context, 'Could not use that folder');
                    }
                  },
                ),
                ListTile(
                  title: const Text('Copies to keep'),
                  trailing: Text('${s.keep}'),
                  onTap: () async {
                    final picked = await pickFromList<int>(context, 'Copies to keep', const [(7, '7'), (14, '14'), (30, '30'), (90, '90')], selected: s.keep);
                    if (picked != null) {
                      await repo.setSetting('backup.keep', '$picked');
                      setState(() {});
                    }
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.backup_outlined),
                  title: const Text('Back up now'),
                  onTap: () async {
                    final f = await b.backupNow();
                    if (context.mounted) showMessage(context, f == null ? 'The backup failed' : 'Backup written');
                  },
                ),
              ],
            ]);
          },
        ),
      ),
    );
  }
}

/// Shows whether reminders can fire on time and lets the owner grant the
/// permissions (FR-N4).
/// Linux only: reminders while ToDoz is closed, through a small timer in the user's own account.
class _BackgroundTile extends StatefulWidget {
  const _BackgroundTile();

  @override
  State<_BackgroundTile> createState() => _BackgroundTileState();
}

class _BackgroundTileState extends State<_BackgroundTile> {
  bool? _on;
  bool _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppScope.of(context).notifications?.backgroundOn().then((v) {
      if (mounted && _on == null) setState(() => _on = v);
    });
  }

  Future<void> _set(bool on) async {
    final c = AppScope.of(context).notifications;
    setState(() => _on = on);
    final running = await c?.setBackground(on) ?? false;
    if (mounted) setState(() => _failed = on && !running);
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        key: const Key('linux-background'),
        secondary: const Icon(Icons.schedule_send_outlined),
        title: const Text('Show reminders when ToDoz is closed'),
        subtitle: Text(_failed
            ? 'This could not be switched on here. Reminders still appear while ToDoz is running.'
            : 'Runs a small timer in your own account that checks once a minute. No ToDoz app stays running. These notifications are plain text, without buttons. Switching this off removes the timer.'),
        value: _on ?? true,
        onChanged: _on == null ? null : _set,
      );
}

class _PermissionTile extends StatefulWidget {
  const _PermissionTile();

  @override
  State<_PermissionTile> createState() => _PermissionTileState();
}

class _PermissionTileState extends State<_PermissionTile> {
  ({bool notifications, bool exact})? _status;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refresh();
  }

  Future<void> _refresh() async {
    final c = AppScope.of(context).notifications;
    final s = await c?.permissionStatus();
    if (mounted) setState(() => _status = s);
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final ok = s != null && s.notifications && s.exact;
    return ListTile(
      leading: Icon(ok ? Icons.check_circle_outline : Icons.warning_amber_rounded, color: ok ? Colors.green : Colors.orange),
      title: Text(ok ? 'Reminders can fire on time' : 'Reminders need permission'),
      subtitle: Text(s == null
          ? 'Checking...'
          : ok
              ? (Platform.isWindows ? 'Reminders appear as Windows notifications, also when ToDoz is closed. Focus assist or Do not disturb can hide them.' : Platform.isLinux ? 'Reminders appear as notifications while ToDoz is running, open or minimised. The switch below decides whether they also appear after you close it.' : 'Notifications and exact alarms are allowed.')
              : [
                  if (!s.notifications) 'Notifications are off.',
                  if (!s.exact) 'Exact alarms are not allowed, so reminders may be a few minutes late.',
                ].join(' ')),
      trailing: ok ? null : const Icon(Icons.chevron_right),
      onTap: ok
          ? null
          : () async {
              await AppScope.of(context).notifications?.requestPermissions();
              await _refresh();
            },
    );
  }
}

/// The code name of this release, from the Greek letters (Alpha, Beta, Gamma...). It does not mean a test version.
/// Change it here and in "Get ToDoz" on the website.
const releaseName = 'Beta';

/// "1.3.0 (build 15), code name Beta". The numbers are read from the installed app itself, so they can never drift from pubspec.yaml.
class _VersionTile extends StatelessWidget {
  const _VersionTile();

  @override
  Widget build(BuildContext context) => FutureBuilder<PackageInfo>(
        future: PackageInfo.fromPlatform(),
        builder: (context, snap) {
          final info = snap.data;
          final text = info == null
              ? ''
              : info.buildNumber.isEmpty
                  ? '${info.version}, code name $releaseName'
                  : '${info.version} (build ${info.buildNumber}), code name $releaseName';
          return ListTile(
            key: const Key('about-version'),
            leading: const Icon(Icons.info_outline),
            title: const Text('Version'),
            subtitle: Text(text),
          );
        },
      );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
        child: Text(text.toUpperCase(), style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

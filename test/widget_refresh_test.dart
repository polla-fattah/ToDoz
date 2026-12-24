import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/platform/today_widget.dart';
import 'package:taskflow/platform/widget_style.dart';
import 'package:taskflow/sync/background_sync.dart';

/// Keeping the Android widget fresh while the app is closed: the ten-minute timer, and the sync on a view switch.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Repo> freshRepo() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureSyncMeta();
    await db.ensureInbox();
    return Repo(db);
  }

  group('the ten-minute timer', () {
    test('waits ten minutes between runs', () {
      expect(shortSyncEvery, const Duration(minutes: 10));
    });

    test('each run books the next one under the other name, so it never replaces the job that is running', () {
      final first = nextShortSync('sync'); // the 15-minute safety net restarts the timer
      final second = nextShortSync(first.task);
      final third = nextShortSync(second.task);
      expect(second.unique, isNot(first.unique));
      expect(third, first);
    });

    test('goes on after a sync, a failure or a skip, and stops when there is nothing to sync with', () {
      expect(keepsSyncing(BackgroundSyncOutcome.synced), isTrue);
      expect(keepsSyncing(BackgroundSyncOutcome.failed), isTrue);
      expect(keepsSyncing(BackgroundSyncOutcome.skippedAppOpen), isTrue);
      expect(keepsSyncing(BackgroundSyncOutcome.notPaired), isFalse);
      expect(keepsSyncing(BackgroundSyncOutcome.signedOut), isFalse);
      expect(keepsSyncing(BackgroundSyncOutcome.switchedOff), isFalse);
    });
  });

  group('switching the widget\'s view', () {
    test('shows the next list at once, then syncs, then redraws with what arrived', () async {
      final repo = await freshRepo();
      final steps = <String>[];
      await switchWidgetSource(
        repo,
        redraw: () async => steps.add('draw ${(await WidgetStyle.load(repo)).source.name}'),
        sync: () async => steps.add('sync'),
      );
      expect(steps, ['draw week', 'sync', 'draw week']);
    });

    test('still redraws when the sync fails', () async {
      final repo = await freshRepo();
      var draws = 0;
      await switchWidgetSource(repo, redraw: () async => draws++, sync: () async => throw Exception('offline'));
      expect(draws, 2);
    });
  });
}

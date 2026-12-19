import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/ui/catalog.dart';
import 'package:taskflow/ui/settings_screen.dart';
import 'package:taskflow/ui/settings_search.dart';

/// The search box at the top of Settings.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> open(WidgetTester tester, {double height = 700}) async {
    PackageInfo.setMockInitialValues(appName: 'ToDoz', packageName: 'dev.polla.todoz', version: '1.0.0', buildNumber: '6', buildSignature: '');
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(500, height);
    addTearDown(tester.view.reset);
    late AppDatabase db;
    late Repo repo;
    await tester.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repo(db, clock: () => DateTime(2026, 12, 18, 9));
      await db.ensureInbox();
    });
    final catalog = Catalog(repo);
    addTearDown(catalog.dispose);
    await tester.pumpWidget(AppScope(catalog: catalog, child: const MaterialApp(home: SettingsScreen())));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const Key('settings-search')), text);
    await tester.pump();
  }

  bool highlighted(WidgetTester tester, String id) {
    final box = tester.widget<DecoratedBox>(find.byKey(Key('settings-glow-$id')));
    return (box.decoration as BoxDecoration).color != Colors.transparent;
  }

  testWidgets('typing a word lists the matching settings with their group', (tester) async {
    await open(tester);
    await type(tester, 'backup');
    expect(find.byKey(const Key('settings-result-export')), findsOneWidget);
    expect(find.byKey(const Key('settings-result-restore')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('settings-result-export')), matching: find.text('Backup')), findsOneWidget);
    await close(tester);
  });

  testWidgets('a result that lives on another screen opens that screen', (tester) async {
    await open(tester);
    await type(tester, 'gemini');
    expect(find.descendant(of: find.byKey(const Key('settings-result-ai')), matching: find.text('Connect an AI assistant')), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings-result-ai')));
    await tester.pumpAndSettle();
    expect(find.text('Calendar and integrations'), findsWidgets); // the integrations screen is now open
    await close(tester);
  });

  testWidgets('a result in the list scrolls to the setting and lights it up for a moment', (tester) async {
    await open(tester);
    final before = tester.getRect(find.byKey(const Key('settings-anchor-restore')));
    expect(before.top, greaterThan(700), reason: 'Restore starts below the screen');
    expect(highlighted(tester, 'restore'), isFalse);

    await type(tester, 'restore');
    await tester.tap(find.byKey(const Key('settings-result-restore')));
    await tester.pumpAndSettle(); // the scroll is an animation

    final after = tester.getRect(find.byKey(const Key('settings-anchor-restore')));
    expect(after.top, inInclusiveRange(0, 700), reason: 'scrolled into view');
    expect(after.bottom, lessThanOrEqualTo(700));
    expect(highlighted(tester, 'restore'), isTrue);
    expect(tester.widget<TextField>(find.byKey(const Key('settings-search'))).controller!.text, isEmpty, reason: 'the box is cleared');
    expect(find.byKey(const Key('settings-result-restore')), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    expect(highlighted(tester, 'restore'), isFalse, reason: 'the light fades');
    await close(tester);
  });

  testWidgets('no match says so, and clearing the box brings the settings back', (tester) async {
    await open(tester);
    await type(tester, 'zzzqqq');
    expect(find.textContaining('Nothing found'), findsOneWidget);
    await type(tester, '');
    expect(find.textContaining('Nothing found'), findsNothing);
    expect(find.text('APPEARANCE'), findsOneWidget);
    await close(tester);
  });

  testWidgets('every setting on the screen can be found: a new one without an index entry fails here', (tester) async {
    await open(tester, height: 6000);
    final exempt = ['ToDoz', 'Daily goal', 'Digest time', 'Reminders are available on', 'Set up sync']; // 'Set up sync' is the Sync entry before pairing
    final names = [for (final e in settingsEntries) e.title.toLowerCase()];
    final missing = <String>[];
    for (final element in find.byType(ListTile).evaluate()) {
      final tile = element.widget as ListTile;
      final title = tile.title;
      if (title is! Text || title.data == null) continue;
      final t = title.data!;
      final anchored = find
          .ancestor(of: find.byWidget(tile), matching: find.byWidgetPredicate((w) => w.key is Key && '${w.key}'.contains('settings-anchor-')))
          .evaluate()
          .isNotEmpty;
      final named = names.any((n) => t.toLowerCase().startsWith(n));
      if (!anchored && !named && !exempt.any(t.startsWith)) missing.add(t);
    }
    expect(missing, isEmpty, reason: 'add these to settingsEntries (and wrap them in an anchor if they are on this screen)');
    await close(tester);
  });
}

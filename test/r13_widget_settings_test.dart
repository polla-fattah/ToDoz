import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/platform/widget_style.dart';
import 'package:taskflow/ui/catalog.dart';
import 'package:taskflow/ui/widget_settings_screen.dart';

/// Settings > Home-screen widget: each choice is saved at once, where the widget reads it from.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late Repo repo;
  late Catalog catalog;

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(500, 1400);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repo(db, clock: () => DateTime(2026, 10, 19, 9));
      await db.ensureInbox();
    });
    catalog = Catalog(repo);
    await tester.pumpWidget(MaterialApp(home: AppScope(catalog: catalog, child: const WidgetSettingsScreen())));
    await settle(tester);
  }

  Future<WidgetStyle> saved(WidgetTester tester) async => (await tester.runAsync(() => WidgetStyle.load(repo)))!;

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    catalog.dispose();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('starts on the defaults and saves a new colour at once', (tester) async {
    await open(tester);
    expect(find.text('Home-screen widget'), findsOneWidget);
    expect((await saved(tester)).palette, WidgetPalette.dark);

    await tester.tap(find.byKey(const Key('widget-palette-blue')));
    await settle(tester);
    expect((await saved(tester)).palette, WidgetPalette.blue);
    await close(tester);
  });

  testWidgets('what it lists, grouping and text size are saved', (tester) async {
    await open(tester);
    await tester.tap(find.descendant(of: find.byKey(const Key('widget-source')), matching: find.text('Inbox')));
    await settle(tester);
    expect((await saved(tester)).source, WidgetSource.inbox);

    await tester.tap(find.byKey(const Key('widget-group')));
    await settle(tester);
    expect((await saved(tester)).group, isFalse);

    await tester.tap(find.descendant(of: find.byKey(const Key('widget-text-size')), matching: find.text('Large')));
    await settle(tester);
    expect((await saved(tester)).textSize, 2);
    await close(tester);
  });

  testWidgets('the opacity slider is saved when it is let go', (tester) async {
    await open(tester);
    await tester.drag(find.byKey(const Key('widget-opacity')), const Offset(-400, 0));
    await settle(tester);
    expect((await saved(tester)).opacity, 20, reason: 'dragged all the way to the left: the least solid, never fully invisible');
    await close(tester);
  });
}

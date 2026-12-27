import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/app.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/ui/catalog.dart';
import 'package:taskflow/ui/task_detail.dart';

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// On Windows and Linux a task opens in a pane on the right of a wide window, as in the web app.
/// Narrow windows and phones and tablets keep the full page.
void main() {
  final computers = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.windows, TargetPlatform.linux});
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late Repo repo;
  late Catalog catalog;

  Future<void> start(WidgetTester tester, {Size size = const Size(1280, 900)}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repo(db, clock: () => DateTime(2026, 10, 19, 9));
      await db.ensureInbox();
      final task = await repo.addTask(title: 'Talk to Sam', dueDate: '2026-10-19');
      await repo.addTask(title: 'Bring the notes', parentId: task);
    });
    catalog = Catalog(repo);
    await tester.pumpWidget(TaskFlowApp(catalog: catalog));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    catalog.dispose();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('Talk to Sam'));
    await settle(tester);
    await settle(tester);
  }

  testWidgets('a wide window opens the task in a pane on the right, with the app still behind it', (tester) async {
    await start(tester);
    await open(tester);
    final pane = tester.getRect(find.byType(TaskDetailPage));
    expect((pane.left, pane.right, pane.height), (800.0, 1280.0, 900.0));
    expect(find.text('Settings'), findsOneWidget); // the sidebar has not been replaced
    await finish(tester);
  }, variant: computers);

  testWidgets('a narrow window opens the task as a full page', (tester) async {
    await start(tester, size: const Size(400, 800));
    await open(tester);
    final page = tester.getRect(find.byType(TaskDetailPage));
    expect((page.left, page.width), (0.0, 400.0));
    await finish(tester);
  }, variant: computers);

  testWidgets('the pane closes with its X, with Esc and with a click outside it', (tester) async {
    await start(tester);
    for (final close in <Future<void> Function()>[
      () => tester.tap(find.byType(CloseButton)),
      () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
      () => tester.tapAt(const Offset(400, 450)),
    ]) {
      await open(tester);
      expect(find.byType(TaskDetailPage), findsOneWidget);
      await close();
      await settle(tester);
      await settle(tester);
      expect(find.byType(TaskDetailPage), findsNothing);
    }
    await finish(tester);
  }, variant: computers);

  testWidgets('a sub-task opened from the pane takes its place instead of stacking on it', (tester) async {
    await start(tester);
    await open(tester);
    await tester.tap(find.descendant(of: find.byType(TaskDetailPage), matching: find.text('Bring the notes')));
    await settle(tester);
    await settle(tester);
    expect(find.byType(TaskDetailPage, skipOffstage: false), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Bring the notes'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await settle(tester);
    await settle(tester);
    expect(find.byType(TaskDetailPage), findsNothing);
    await finish(tester);
  }, variant: computers);

  testWidgets('an editor opens beside its line in the pane, and as a sheet on a narrow window', (tester) async {
    for (final (size, beside) in [(const Size(1280, 900), true), (const Size(400, 800), false)]) {
      await start(tester, size: size);
      await open(tester);
      await tester.tap(find.byKey(const Key('line-when')));
      await settle(tester);
      await settle(tester);
      final row = tester.getRect(find.text('Takes'));
      expect(row.right < tester.getRect(find.byKey(const Key('line-when'))).left, beside);
      if (!beside) expect(tester.getRect(find.byType(BottomSheet)).bottom, 800.0);
      await tester.tap(find.text('Done'));
      await settle(tester);
      await settle(tester);
      expect(find.text('Takes'), findsNothing);
      expect(find.byType(TaskDetailPage), findsOneWidget);
      await finish(tester);
    }
  }, variant: computers);

  testWidgets('a wide Android screen keeps the page it had: beside the sidebar, not a pane', (tester) async {
    await start(tester); // 1280 wide: a tablet, or a phone held sideways
    await open(tester);
    final page = tester.getRect(find.byType(TaskDetailPage));
    expect((page.left, page.width), (281.0, 999.0));
    expect(find.byType(CloseButton), findsNothing);
    await finish(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

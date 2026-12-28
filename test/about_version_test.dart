import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/ui/catalog.dart';
import 'package:taskflow/ui/settings_screen.dart';

/// Settings > About shows which version of the app is installed.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> open(WidgetTester tester, {required String build}) async {
    PackageInfo.setMockInitialValues(
      appName: 'ToDoz',
      packageName: 'dev.polla.todoz',
      version: '1.2.3',
      buildNumber: build,
      buildSignature: '',
    );
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(500, 3000);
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
    await tester.pumpWidget(MaterialApp(home: AppScope(catalog: catalog, child: const SettingsScreen())));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('About shows the version and build number', (tester) async {
    await open(tester, build: '7');
    final tile = find.byKey(const Key('about-version'));
    await tester.ensureVisible(tile);
    expect(find.descendant(of: tile, matching: find.text('Version')), findsOneWidget);
    expect(find.descendant(of: tile, matching: find.text('1.2.3 (build 7), code name $releaseName')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('without a build number it shows just the version', (tester) async {
    await open(tester, build: '');
    final tile = find.byKey(const Key('about-version'));
    await tester.ensureVisible(tile);
    expect(find.descendant(of: tile, matching: find.text('1.2.3, code name $releaseName')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}

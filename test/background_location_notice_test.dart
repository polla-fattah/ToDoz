import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/platform/geofence_service.dart';
import 'package:taskflow/ui/location_dialogs.dart';
import 'package:taskflow_geofence/taskflow_geofence.dart';

/// A service that records whether Android's own location question would have been asked.
class _FakeService extends GeofenceService {
  _FakeService(super.repo);
  int asked = 0;

  @override
  Future<GeofenceStatus> requestPermissions() async {
    asked++;
    return const GeofenceStatus(playServices: true, fineLocation: true, backgroundLocation: true, watching: 0);
  }
}

const _needsAccess = GeofenceStatus(playServices: true, fineLocation: false, backgroundLocation: false, watching: 0);
const _hasAccess = GeofenceStatus(playServices: true, fineLocation: true, backgroundLocation: true, watching: 1);

/// The notice Google Play requires before location "all the time" is requested.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late _FakeService service;
  GeofenceStatus? result;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    service = _FakeService(Repo(db));
    result = null;
  });
  tearDown(() => db.close());

  Future<void> open(WidgetTester tester, GeofenceStatus status) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async => result = await requestLocationAccess(context, service, status),
              child: const Text('Ask'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
  }

  testWidgets('says what is used, why, and that it includes when the app is closed, before anything is asked', (tester) async {
    await open(tester, _needsAccess);
    expect(find.text('Location, even when ToDoz is closed'), findsOneWidget);
    expect(find.textContaining('all the time'), findsWidgets);
    expect(find.textContaining('closed or not in use'), findsOneWidget);
    expect(find.textContaining('keeps no location history'), findsOneWidget);
    expect(service.asked, 0, reason: "Android's question must wait for the person to agree");
  });

  testWidgets('Continue asks Android for the permission', (tester) async {
    await open(tester, _needsAccess);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(service.asked, 1);
    expect(result?.backgroundLocation, true);
  });

  testWidgets('Not now asks for nothing and leaves the status as it was', (tester) async {
    await open(tester, _needsAccess);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(service.asked, 0);
    expect(result, same(_needsAccess));
  });

  testWidgets('tapping outside the notice is not a yes', (tester) async {
    await open(tester, _needsAccess);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text('Location, even when ToDoz is closed'), findsOneWidget, reason: 'it stays until the person chooses');
    expect(service.asked, 0);
  });

  testWidgets('no notice when location "all the time" is already allowed', (tester) async {
    await open(tester, _hasAccess);
    expect(find.text('Location, even when ToDoz is closed'), findsNothing);
    expect(service.asked, 1);
  });
}

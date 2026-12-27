import 'package:taskflow/data/database.dart';

/// Undoes what schema version 9 added (how a task's reminders alert). Triggers must be dropped first.
Future<void> dropVersion9(AppDatabase db) async {
  for (final c in ['alert_mode', 'speak_title']) {
    await db.customStatement('ALTER TABLE tasks DROP COLUMN $c');
  }
}

/// Undoes what schema versions 8 (places and location reminders) and 9 added, so a test can reshape a current database
/// to look like an older one. Triggers must be dropped first.
Future<void> dropVersion8(AppDatabase db) async {
  await dropVersion9(db);
  await db.customStatement('DROP TABLE location_reminders');
  await db.customStatement('DROP TABLE places');
}

/// Undoes what schema versions 7 to 9 added, so a test can reshape a current database
/// to look like an older one. Triggers must be dropped first.
Future<void> dropVersion7(AppDatabase db) async {
  await dropVersion8(db);
  for (final c in ['assignee_id', 'assigned_by']) {
    await db.customStatement('ALTER TABLE tasks DROP COLUMN $c');
  }
  await db.customStatement('ALTER TABLE comments DROP COLUMN author_id');
  await db.customStatement('DROP TABLE reactions');
  await db.customStatement('DROP TABLE shared_projects');
}

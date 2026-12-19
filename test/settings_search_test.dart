import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/ui/settings_search.dart';

/// The words people type into Settings search, and what they should find.
void main() {
  List<String> titles(String q) => [for (final e in searchSettings(q)) e.title];

  test('nothing typed finds nothing', () {
    expect(searchSettings(''), isEmpty);
    expect(searchSettings('   '), isEmpty);
  });

  test('a word that matches nothing finds nothing', () {
    expect(searchSettings('zzzqqq'), isEmpty);
  });

  test('a name is found whatever the capital letters', () {
    expect(titles('BACKUP'), contains('Export backup'));
    expect(titles('backup'), contains('Restore from backup'));
  });

  test('words people would use find the setting, not only its exact name', () {
    expect(titles('pin'), contains('App lock'));
    expect(titles('fingerprint'), contains('App lock'));
    expect(titles('dark'), contains('Theme'));
    expect(titles('monday'), contains('Week starts on'));
    expect(titles('erase'), contains('Delete all my data'));
  });

  test('the AI assistants are found by name', () {
    for (final q in ['claude', 'gemini', 'chatgpt', 'ai']) {
      expect(titles(q), contains('Connect an AI assistant'), reason: q);
    }
  });

  test('every word typed must match: more words narrow the result', () {
    final one = titles('backup');
    final two = titles('daily backup');
    expect(two, contains('Automatic daily backup'));
    expect(two.length, lessThan(one.length));
  });

  test('a word matches the start of a word, not the middle of one', () {
    expect(titles('ai'), isNot(contains('Daily digest'))); // "daily" has "ai" inside
    expect(titles('mail'), isEmpty); // nothing starts with "mail"
  });

  test('a match in the name comes before a match only in the extra words', () {
    final r = titles('reminder');
    expect(r, containsAll(['Automatic reminder', 'Places']));
    expect(r.indexOf('Automatic reminder'), lessThan(r.indexOf('Places')));
  });

  test('the index is sound: unique ids, every entry has a name, group and words, and a place to go', () {
    final ids = <String>{};
    for (final e in settingsEntries) {
      expect(ids.add(e.id), isTrue, reason: 'duplicate id ${e.id}');
      expect(e.title, isNotEmpty);
      expect(e.group, isNotEmpty);
      expect(e.words, isNotEmpty, reason: e.id);
      expect((e.anchor == null) != (e.page == null), isTrue, reason: '${e.id} needs exactly one of anchor or page');
    }
  });
}

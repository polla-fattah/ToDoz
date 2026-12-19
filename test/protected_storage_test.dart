import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/security/protected_storage.dart';
import 'package:taskflow/sync/secure_token_store.dart';

/// A keyring that works.
class _GoodKeyring implements Keyring {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// A machine with no keyring: every call fails.
class _NoKeyring implements Keyring {
  @override
  Future<String?> read(String key) async => throw StateError('no keyring');
  @override
  Future<void> write(String key, String value) async => throw StateError('no keyring');
  @override
  Future<void> delete(String key) async => throw StateError('no keyring');
}

void main() {
  late Directory dir;
  late SecretFile file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('todoz_secret_');
    file = SecretFile.inDirectory(Directory('${dir.path}${Platform.pathSeparator}data'));
    ProtectedStorage.fileInUse.value = false;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  File secretsFile() => File('${dir.path}${Platform.pathSeparator}data${Platform.pathSeparator}secrets.json');

  test('uses the keyring when there is one and writes no file', () async {
    final keyring = _GoodKeyring();
    final store = ProtectedStorage(keyring: keyring, fallback: file);
    await store.write('k', 'v');
    expect(await store.read('k'), 'v');
    expect(keyring.values['k'], 'v');
    expect(secretsFile().existsSync(), isFalse);
    expect(ProtectedStorage.fileInUse.value, isFalse);
  });

  test('without a keyring the secret goes to the private file and can be read back', () async {
    final store = ProtectedStorage(keyring: _NoKeyring(), fallback: file);
    await store.write('k', 'v');
    expect(secretsFile().existsSync(), isTrue);
    expect(await store.read('k'), 'v');
    expect(ProtectedStorage.fileInUse.value, isTrue);
    // a second instance (the next app start) finds it
    expect(await ProtectedStorage(keyring: _NoKeyring(), fallback: file).read('k'), 'v');
  });

  test('delete removes it from the file', () async {
    final store = ProtectedStorage(keyring: _NoKeyring(), fallback: file);
    await store.write('k', 'v');
    await store.delete('k');
    expect(await store.read('k'), isNull);
    expect(secretsFile().readAsStringSync(), '{}');
  });

  test('a working keyring clears an old copy left in the file', () async {
    await ProtectedStorage(keyring: _NoKeyring(), fallback: file).write('k', 'old');
    final keyring = _GoodKeyring();
    await ProtectedStorage(keyring: keyring, fallback: file).write('k', 'new');
    expect(await ProtectedStorage(keyring: _NoKeyring(), fallback: file).read('k'), isNull);
    expect(keyring.values['k'], 'new');
  });

  test('a damaged file holds nothing and is replaced on the next write', () async {
    secretsFile().createSync(recursive: true);
    secretsFile().writeAsStringSync('not json {');
    final store = ProtectedStorage(keyring: _NoKeyring(), fallback: file);
    expect(await store.read('k'), isNull);
    await store.write('k', 'v');
    expect(await store.read('k'), 'v');
  });

  test('without a fallback (other systems) a keyring failure is still an error on write', () async {
    final store = ProtectedStorage.keyringOnly(_NoKeyring());
    expect(() => store.write('k', 'v'), throwsA(isA<StateError>()));
    expect(await store.read('k'), isNull);
  });

  test('the token store works through the fallback', () async {
    final tokens = SecureTokenStore(ProtectedStorage(keyring: _NoKeyring(), fallback: file));
    expect(await tokens.read(), isNull);
    await tokens.write('abc');
    expect(await tokens.read(), 'abc');
    await tokens.clear();
    expect(await tokens.read(), isNull);
  });

  test('the file is private to the user', () async {
    final store = ProtectedStorage(keyring: _NoKeyring(), fallback: file);
    await store.write('k', 'v');
    final mode = Process.runSync('stat', ['-c', '%a', secretsFile().path]).stdout.toString().trim();
    final folder = Process.runSync('stat', ['-c', '%a', secretsFile().parent.path]).stdout.toString().trim();
    expect(mode, '600');
    expect(folder, '700');
  }, skip: Platform.isWindows ? 'file modes only exist on Linux' : false);
}

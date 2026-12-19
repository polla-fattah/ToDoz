import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Where small secrets live (the sync token, the app-lock PIN hash).
///
/// The platform's protected storage always comes first (Android Keystore,
/// Windows credential store, the Linux keyring). On Linux a machine may have no
/// keyring running (a minimal desktop, a container, WSL). There, and only there,
/// a secret falls back to a private file that only the current user can read.
/// That is weaker than a keyring, so the app says so ([fileInUse]).
class ProtectedStorage {
  ProtectedStorage({Keyring? keyring, SecretFile? fallback})
      : _keyring = keyring ?? const PlatformKeyring(),
        _fallback = fallback ?? (!kIsWeb && Platform.isLinux ? SecretFile.standard() : null);

  /// Only the keyring, never a file (what every system except Linux uses).
  ProtectedStorage.keyringOnly(Keyring keyring)
      : _keyring = keyring,
        _fallback = null;

  final Keyring _keyring;
  final SecretFile? _fallback;

  /// True once a secret had to be kept in the private file because there is no keyring.
  static final ValueNotifier<bool> fileInUse = ValueNotifier(false);

  Future<String?> read(String key) async {
    try {
      final value = await _keyring.read(key);
      if (value != null) return value;
    } catch (_) {
      // no keyring, or unreadable: look in the private file
    }
    final file = _fallback;
    if (file == null) return null;
    try {
      final value = await file.read(key);
      if (value != null) fileInUse.value = true;
      return value;
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String key, String value) async {
    try {
      await _keyring.write(key, value);
      await _forgetInFile(key); // a stale copy must not outlive the protected one
      return;
    } catch (_) {
      if (_fallback == null) rethrow;
    }
    await _fallback.write(key, value);
    fileInUse.value = true;
  }

  Future<void> delete(String key) async {
    try {
      await _keyring.delete(key);
    } catch (_) {
      // nothing to delete there
    }
    await _forgetInFile(key);
  }

  Future<void> _forgetInFile(String key) async {
    try {
      await _fallback?.delete(key);
    } catch (_) {}
  }
}

/// The platform's protected storage, as the few calls this app needs.
abstract class Keyring {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Android Keystore, Windows credential store, or the Linux keyring (via flutter_secure_storage).
class PlatformKeyring implements Keyring {
  const PlatformKeyring();
  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// A small JSON file of secrets, readable only by the current user (mode 600 in a 700 folder).
class SecretFile {
  SecretFile(this._locate);

  /// A file called `secrets.json` inside [directory].
  SecretFile.inDirectory(Directory directory) : this(() async => File('${directory.path}${Platform.pathSeparator}secrets.json'));

  /// In the app's own data folder (on Linux: ~/.local/share/dev.polla.todoz).
  SecretFile.standard()
      : this(() async {
          final dir = await getApplicationSupportDirectory();
          return File('${dir.path}${Platform.pathSeparator}secrets.json');
        });

  final Future<File> Function() _locate;

  Future<String?> read(String key) async => (await _load())[key];

  Future<void> write(String key, String value) async {
    final values = await _load();
    values[key] = value;
    await _save(values);
  }

  Future<void> delete(String key) async {
    final values = await _load();
    if (values.remove(key) == null) return;
    await _save(values);
  }

  Future<Map<String, String>> _load() async {
    final file = await _locate();
    if (!await file.exists()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) return {for (final e in decoded.entries) '${e.key}': '${e.value}'};
    } on FormatException {
      // a damaged file holds nothing usable
    }
    return {};
  }

  Future<void> _save(Map<String, String> values) async {
    final file = await _locate();
    await file.parent.create(recursive: true);
    await _restrict(file.parent.path, '700');
    final temp = File('${file.path}.tmp');
    await temp.writeAsString('');
    try {
      await _restrict(temp.path, '600'); // before any secret is written into it
      await temp.writeAsString(jsonEncode(values), flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  /// Only the current user may read it. Refuses to store a secret if that cannot be done.
  Future<void> _restrict(String path, String mode) async {
    if (Platform.isWindows) return; // the user profile folder is already private to the user
    final result = await Process.run('chmod', [mode, path]);
    if (result.exitCode != 0) throw FileSystemException('Could not make the file private', path);
  }
}

import 'protected_storage.dart';

/// Small secrets (the app-lock PIN hash) kept in the platform's protected
/// storage, never in the database or in a backup.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class SecureSecretStore implements SecretStore {
  SecureSecretStore([ProtectedStorage? storage]) : _storage = storage ?? ProtectedStorage();
  final ProtectedStorage _storage;

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) => _storage.write(key, value);

  @override
  Future<void> delete(String key) => _storage.delete(key);
}

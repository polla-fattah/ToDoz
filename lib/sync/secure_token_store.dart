import '../security/protected_storage.dart';
import 'sync_service.dart';

/// Keeps the device token in the platform's protected storage (Android
/// Keystore, Windows credential store, the Linux keyring), never in the
/// database or a backup (SEC-3). Where a Linux machine has no keyring it uses a
/// private file instead (see [ProtectedStorage]).
class SecureTokenStore implements TokenStore {
  SecureTokenStore([ProtectedStorage? storage]) : _storage = storage ?? ProtectedStorage();

  final ProtectedStorage _storage;
  static const _key = 'taskflow.sync.token';

  @override
  Future<String?> read() async {
    try {
      return await _storage.read(_key);
    } catch (_) {
      return null; // unreadable (for example after a reinstall): the device must pair again
    }
  }

  @override
  Future<void> write(String token) => _storage.write(_key, token);

  @override
  Future<void> clear() => _storage.delete(_key);
}

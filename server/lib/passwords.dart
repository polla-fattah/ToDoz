/// Passwords for the users-admin page (`/admin`), the only place ToDoz has any. Kept as salted argon2id in the usual
/// `$argon2id$v=19$m=...,t=...,p=...$salt$hash` form, so the settings travel with each hash and can be raised later.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

const minPasswordLength = 12;
const maxPasswordLength = 200;

/// How much work a hash takes. The default is what OWASP recommends for argon2id (19 MiB, two passes); tests use less.
class PasswordCost {
  const PasswordCost({this.memoryKiB = 19456, this.iterations = 2, this.parallelism = 1});
  final int memoryKiB;
  final int iterations;
  final int parallelism;
}

Future<List<int>> _derive(String password, List<int> salt, PasswordCost cost, int length) async {
  final argon = Argon2id(memory: cost.memoryKiB, iterations: cost.iterations, parallelism: cost.parallelism, hashLength: length);
  final key = await argon.deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  return key.extractBytes();
}

String _encode(List<int> bytes) => base64.encode(bytes).replaceAll('=', '');

List<int> _decode(String text) => base64.decode(base64.normalize(text));

/// Runs in its own isolate: hashing is slow on purpose and must not hold up everyone's sync.
Future<String> hashPassword(String password, {PasswordCost cost = const PasswordCost()}) {
  final random = Random.secure();
  final salt = [for (var i = 0; i < 16; i++) random.nextInt(256)];
  return Isolate.run(() async {
    final hash = await _derive(password, salt, cost, 32);
    return '\$argon2id\$v=19\$m=${cost.memoryKiB},t=${cost.iterations},p=${cost.parallelism}\$${_encode(salt)}\$${_encode(hash)}';
  });
}

/// A well-formed hash that no password gives, which still takes the full work to check.
String unmatchableHash(PasswordCost cost) {
  final zeros = 'A' * 64;
  return '\$argon2id\$v=19\$m=${cost.memoryKiB},t=${cost.iterations},p=${cost.parallelism}\$${zeros.substring(0, 22)}\$${zeros.substring(0, 43)}';
}

final _format = RegExp(r'^\$argon2id\$v=19\$m=(\d{1,7}),t=(\d{1,2}),p=(\d)\$([A-Za-z0-9+/]{11,86})\$([A-Za-z0-9+/]{22,86})$');

/// True if [password] is the one [encoded] was made from. Anything that is not such a hash matches nothing.
Future<bool> verifyPassword(String password, String encoded) async {
  final match = _format.firstMatch(encoded);
  if (match == null) return false;
  final cost = PasswordCost(memoryKiB: int.parse(match[1]!), iterations: int.parse(match[2]!), parallelism: int.parse(match[3]!));
  // A hash that asks for absurd amounts of work is damaged, not something to attempt.
  if (cost.memoryKiB < 8 || cost.memoryKiB > 262144 || cost.iterations < 1 || cost.iterations > 16 || cost.parallelism < 1) return false;
  final salt = match[4]!;
  final wanted = match[5]!;
  return Isolate.run(() async {
    final expected = _decode(wanted);
    final got = await _derive(password, _decode(salt), cost, expected.length);
    var difference = got.length ^ expected.length;
    for (var i = 0; i < expected.length && i < got.length; i++) {
      difference |= got[i] ^ expected[i];
    }
    return difference == 0;
  });
}

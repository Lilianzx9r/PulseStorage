// lib/services/connections_db.dart
//
// Base de données SQLite chiffrée — multiplateforme via sqflite_common_ffi.
// Chiffrement : PBKDF2-SHA256 (200k iter) + XOR stream + HMAC-SHA256
// Compatible avec le format connections_db.py BeeWare.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/connection.dart';
import 'obfuscation.dart';

const _pbkdf2Iter = 200000;
const _saltLen    = 32;
const _keyLen     = 32;
const _dbEncName  = 'connections.enc';

// Connexions pré-configurées (obfusquées) — identiques à BeeWare
final _builtinConnections = [
  BoxConnection(
    name: 'media00@laposte.net',
    clientIdEnc:     'fAcW_FjdYag5hAwapeUFLsBZhCxxpeBSR-8oZtYAnq4',
    clientSecretEnc: 'KRtDr2XuG7Bpghd48qEdcc17wmlgm_sYPogGXq4-m-Y',
  ),
  BoxConnection(
    name: 'media01@laposte.net',
    clientIdEnc:     'KkcU80rQOqFimhYb9OFUMIxZxylqqrNBQes4eYQax_s',
    clientSecretEnc: 'cx9w9HbBHIJqiQNlo6cgC9QGwRB7ndEZLoI2Y7oEnNI',
  ),
];

// ── PBKDF2-SHA256 maison ──────────────────────────────────

Uint8List _deriveKey(String password, Uint8List salt) {
  final pwBytes = utf8.encode(password);
  final hmac = Hmac(sha256, pwBytes);

  Uint8List prf(List<int> data) =>
      Uint8List.fromList(hmac.convert(data).bytes);

  final result = Uint8List(_keyLen);
  final blockCount = (_keyLen / 32).ceil();

  for (var i = 1; i <= blockCount; i++) {
    final intBytes = Uint8List(4)
      ..buffer.asByteData().setUint32(0, i, Endian.big);
    var u = prf([...salt, ...intBytes]);
    final block = Uint8List.fromList(u);
    for (var j = 1; j < _pbkdf2Iter; j++) {
      u = prf(u);
      for (var k = 0; k < block.length; k++) block[k] ^= u[k];
    }
    final offset = (i - 1) * 32;
    final end = (offset + 32).clamp(0, _keyLen);
    result.setRange(offset, end, block);
  }
  return result;
}

Uint8List _xorStream(Uint8List data, Uint8List key) {
  final out = Uint8List(data.length);
  var block = Uint8List.fromList(key);
  for (var i = 0; i < data.length; i += _keyLen) {
    final iBytes = Uint8List(4)
      ..buffer.asByteData().setUint32(0, i ~/ _keyLen, Endian.big);
    block = Uint8List.fromList(sha256.convert([...block, ...iBytes]).bytes);
    final end = (i + _keyLen).clamp(0, data.length);
    for (var j = i; j < end; j++) out[j] = data[j] ^ block[j - i];
  }
  return out;
}

Uint8List _hmacSign(Uint8List key, Uint8List data) =>
    Uint8List.fromList(Hmac(sha256, key).convert(data).bytes);

bool _secureEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var r = 0;
  for (var i = 0; i < a.length; i++) r |= a[i] ^ b[i];
  return r == 0;
}

Uint8List _encryptPayload(Uint8List plain, String password) {
  final salt = Uint8List(_saltLen);
  final rng = Random.secure();
  for (var i = 0; i < _saltLen; i++) salt[i] = rng.nextInt(256);
  final key = _deriveKey(password, salt);
  final enc = _xorStream(plain, key);
  final mac = _hmacSign(key, enc);
  return Uint8List.fromList([...salt, ...mac, ...enc]);
}

Uint8List _decryptPayload(Uint8List blob, String password) {
  final salt = blob.sublist(0, _saltLen);
  final mac  = blob.sublist(_saltLen, _saltLen + 32);
  final enc  = blob.sublist(_saltLen + 32);
  final key  = _deriveKey(password, salt);
  if (!_secureEqual(mac, _hmacSign(key, enc))) {
    throw Exception('Mot de passe incorrect ou fichier corrompu.');
  }
  return _xorStream(enc, key);
}

// ── ConnectionsDB ─────────────────────────────────────────

class ConnectionsDB {
  String? _password;
  Database? _db;
  late String _encPath;
  bool _initialized = false;

  bool get isLocked => _password == null;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    final dir = await getApplicationDocumentsDirectory();
    _encPath = p.join(dir.path, _dbEncName);
  }

  // ── Déverrouillage ────────────────────────────────────────

  /// Retourne true si le mot de passe est correct (ou si c'est la 1ère fois).
  Future<bool> unlock(String password) async {
    if (password.isEmpty) return false;
    await initialize();

    final encFile = File(_encPath);
    if (!encFile.existsSync()) {
      // Première utilisation : créer la BDD
      _password = password;
      await _openDb();
      await _populateBuiltins();
      await _flush();
      return true;
    }

    try {
      final blob = await encFile.readAsBytes();
      final plain = _decryptPayload(blob, password);
      _password = password;
      await _openDb();
      await _restoreFromJson(utf8.decode(plain));
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── SQLite en mémoire ─────────────────────────────────────

  Future<void> _openDb() async {
    // inMemoryDatabasePath fonctionne avec sqflite_common_ffi
    _db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute('''
          CREATE TABLE connections (
            name             TEXT PRIMARY KEY,
            local_folder     TEXT DEFAULT '',
            local_folder2    TEXT DEFAULT '',
            client_id_enc    TEXT DEFAULT '',
            client_secret_enc TEXT DEFAULT '',
            description      TEXT DEFAULT '',
            box_user_id      TEXT DEFAULT '',
            box_login        TEXT DEFAULT '',
            box_link_folder1 TEXT DEFAULT '',
            box_link_folder2 TEXT DEFAULT ''
          )
        '''),
      ),
    );
  }

  Future<void> _populateBuiltins() async {
    for (final c in _builtinConnections) {
      await _upsertRaw(c);
    }
  }

  Future<void> _restoreFromJson(String json) async {
    final rows = (jsonDecode(json) as List<dynamic>)
        .cast<Map<String, dynamic>>();
    for (final row in rows) {
      await _db!.insert(
        'connections',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  // ── Persistance ───────────────────────────────────────────

  Future<void> _flush() async {
    if (_db == null || _password == null) return;
    final rows = await _db!.query('connections');
    final plain = utf8.encode(jsonEncode(rows));
    final blob = _encryptPayload(Uint8List.fromList(plain), _password!);
    await File(_encPath).writeAsBytes(blob);
  }

  // ── CRUD ─────────────────────────────────────────────────

  Future<List<BoxConnection>> all() async {
    if (_db == null) return List.from(_builtinConnections);
    final rows = await _db!.query('connections');
    return rows.map(BoxConnection.fromMap).toList();
  }

  Future<BoxConnection?> get(String name) async {
    if (_db == null) return null;
    final rows = await _db!.query(
      'connections',
      where: 'name = ?',
      whereArgs: [name],
    );
    if (rows.isEmpty) return null;
    return BoxConnection.fromMap(rows.first);
  }

  Future<void> upsert(BoxConnection conn) async {
    if (_db == null) return;
    await _upsertRaw(conn);
    await _flush();
  }

  Future<void> _upsertRaw(BoxConnection conn) async {
    await _db!.insert(
      'connections',
      conn.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> delete(String name) async {
    if (_db == null) return;
    await _db!.delete('connections', where: 'name = ?', whereArgs: [name]);
    await _flush();
  }

  Future<bool> changePassword(String oldPw, String newPw) async {
    if (_password != oldPw) return false;
    _password = newPw;
    await _flush();
    return true;
  }
}

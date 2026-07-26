// lib/services/crypto_service.dart
//
// Port Dart exact de com.cloudexplorer.Cryptage (Java).
//
// Trois modes :
//   encode=0 → CryptFileName / CryptDirectory
//              XOR avec pas variable : step = (uBit(k[j]) - '0')²
//              + MyBase64 + remplacement / → -001-  & → -002-
//
//   encode=1 → CryptLevel1
//              XOR simple (i++), préfixe "06" + base64
//              + remplacement / → -001-  & → -002-
//
//   encode=2 → CryptContent / DeCryptContent
//              XOR simple (i++), préfixe "06" + bytes bruts (ISO-8859-1)
//
// Clé : "121122323162394977689582560919687795" (UTF-8)
// c0  : '0'.codeUnitAt(0) = 48
//
import 'dart:convert';
import 'dart:typed_data';

// ── Helpers base36 ────────────────────────────────────────

String _toBase36(int n) {
  const digits = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  if (n == 0) return '0';
  var result = '';
  var q = n;
  while (q > 0) {
    result = digits[q % 36] + result;
    q ~/= 36;
  }
  return result;
}

int _fromBase36(String s) {
  const digits = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  final upper = s.toUpperCase();
  var result = 0;
  for (var i = 0; i < upper.length; i++) {
    final d = digits.indexOf(upper[i]);
    if (d < 0) throw FormatException('Caractère invalide en base36: ${upper[i]}');
    result = result * 36 + d;
  }
  return result;
}

// ── CryptoService ─────────────────────────────────────────

class CryptoService {
  static const _keyStr = '121122323162394977689582560919687795';
  static final _key    = Uint8List.fromList(_keyStr.codeUnits); // ASCII = UTF-8 ici
  static const _kl     = _keyStr.length; // 36
  static const _c0     = 0x30;           // '0'
  static const _limit  = 10000000;
  static const _ver    = '06';

  // ── uBit : équivalent Java uBit(byte signed) ─────────────
  static int _uBit(int signed) => (256 + signed) % 256;

  // ── Encodage Latin-1 ──────────────────────────────────────
  // Java utilise ISO-8859-1 pour CryptContent (encode=2)
  static Uint8List _toLatin1(String s) =>
      Uint8List.fromList(s.runes.map((r) => r & 0xFF).toList());

  static String _fromLatin1(Uint8List b) =>
      String.fromCharCodes(b);

  // ── XOR mode 0 : pas variable (CryptFileName/Directory) ───
  //    for (i, j): s[i] ^= k[j]; i += (uBit(k[j]) - c0)²
  static Uint8List _xorVariable(Uint8List s) {
    final res = Uint8List.fromList(s);
    final length = res.length;
    var i = 0;
    while (i < length && i < _limit) {
      for (var j = 0; j < _kl && i < length; j++) {
        res[i] ^= _key[j];
        final kj   = _uBit(_key[j]);
        final step = (kj - _c0) * (kj - _c0);
        i += step == 0 ? 1 : step;
      }
    }
    return res;
  }

  // ── XOR mode 1/2 : pas fixe (CryptLevel1, CryptContent) ──
  //    for (i, j): s[i] ^= k[j]; i++; j++
  static Uint8List _xorSimple(Uint8List s) {
    final res = Uint8List.fromList(s);
    final length = res.length;
    var i = 0;
    while (i < length && i < _limit) {
      for (var j = 0; j < _kl && i < length; j++, i++) {
        res[i] ^= _key[j];
      }
    }
    return res;
  }

  // ── Base64 standard (MyBase64 Java = java.util.Base64) ───
  static String _b64Encode(Uint8List data) =>
      base64.encode(data);

  static Uint8List _b64Decode(String s) =>
      base64.decode(s);

  // ── Substitution / → -001-  & → -002- ────────────────────
  static String _escape(String s) =>
      s.replaceAll('/', '-001-').replaceAll('&', '-002-');

  static String _unescape(String s) =>
      s.replaceAll('-001-', '/').replaceAll('-002-', '&');

  // ═══════════════════════════════════════════════════════════
  // PUBLIC API
  // ═══════════════════════════════════════════════════════════

  // ── CryptContent (encode=2) ───────────────────────────────
  // Contenu fichier : XOR simple + préfixe "06" + bytes bruts
  Uint8List cryptContent(Uint8List plain) {
    final encrypted = _xorSimple(plain);
    final version   = _toLatin1(_ver);
    final result    = Uint8List(version.length + encrypted.length);
    result.setAll(0,              version);
    result.setAll(version.length, encrypted);
    return result;
  }

  Uint8List decryptContent(Uint8List data) {
    // Sauter le préfixe "06" (2 octets)
    final payload   = data.sublist(2);
    return _xorSimple(payload);
  }

  // ── CryptFileName (encode=0, date != -1) ─────────────────
  // Nom de fichier : XOR variable + base64 + escape + "_" + date base36
  String cryptFileName(String name, int dateMs) {
    if (name == '/' || name.isEmpty) return '';
    final raw      = Uint8List.fromList(utf8.encode(name));
    final xored    = _xorVariable(raw);
    final b64      = _b64Encode(xored);
    final escaped  = _escape(b64);
    // Stocker en SECONDES pour compatibilité avec l'app Java originale
    final dateS    = dateMs ~/ 1000;
    final fdate    = _toBase36(dateS);
    // Tronquer si nécessaire (limite 255 chars)
    var formated   = escaped;
    if (fdate.length + 1 + formated.length >= 255) {
      formated = formated.substring(0, 255 - 1 - fdate.length);
    }
    return '${formated}_$fdate';
  }

  String? decryptFileName(String encName) {
    if (encName.isEmpty || encName.contains('__boxdrive')) return encName;
    try {
      // Extraire la date (après le dernier '_')
      final p = encName.lastIndexOf('_');
      if (p == -1) return null;
      // dateStr ignorée ici, on renvoie juste le nom
      final filePart = encName.substring(0, p);
      final unescaped = _unescape(filePart);
      final raw       = _b64Decode(unescaped);
      final plain     = _xorVariable(raw);
      return utf8.decode(plain, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  int? decryptFileDateMs(String encName) {
    try {
      final p = encName.lastIndexOf('_');
      if (p == -1) return null;
      final raw = _fromBase36(encName.substring(p + 1));
      // L'app Java originale stocke la date en SECONDES epoch.
      // Si la valeur est < 10^10 c'est en secondes → convertir en ms.
      // Les timestamps en ms sont toujours > 10^10 (depuis ~2001).
      return raw < 10000000000 ? raw * 1000 : raw;
    } catch (_) {
      return null;
    }
  }

  bool isEncryptedFile(String name) {
    // Un fichier chiffré contient '_' et le segment après est du base36
    final p = name.lastIndexOf('_');
    if (p == -1) return false;
    try {
      _fromBase36(name.substring(p + 1));
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── CryptDirectory (encode=0, date=-1) ───────────────────
  // Dossier : XOR variable + base64 + escape (pas de date)
  String cryptDirectory(String name) {
    if (name == '/' || name.isEmpty) return '';
    final raw     = Uint8List.fromList(utf8.encode(name));
    final xored   = _xorVariable(raw);
    final b64     = _b64Encode(xored);
    return _escape(b64);
  }

  String? decryptDirectory(String encName) {
    if (encName.isEmpty || encName.contains('__boxdrive')) return encName;
    try {
      final unescaped = _unescape(encName);
      final raw       = _b64Decode(unescaped);
      final plain     = _xorVariable(raw);
      return utf8.decode(plain, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  bool isEncryptedDirectory(String name) {
    // Un dossier chiffré ne contient pas '_' et est du base64+escape valide
    if (name.contains('_')) return false;
    try {
      final unescaped = _unescape(name);
      _b64Decode(unescaped);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── CryptLevel1 (encode=1) ────────────────────────────────
  // Utilisé pour les noms dans certains cas (ex: sync)
  // XOR simple + préfixe "06" + base64 + escape
  String cryptLevel1(String name) {
    final raw     = Uint8List.fromList(utf8.encode(name));
    final xored   = _xorSimple(raw);
    final b64     = _ver + _b64Encode(xored);
    return _escape(b64);
  }

  String? decryptLevel1(String encName) {
    try {
      final unescaped = _unescape(encName);
      // Sauter le préfixe "06"
      final b64       = unescaped.substring(2);
      final raw       = _b64Decode(b64);
      final plain     = _xorSimple(raw);
      return utf8.decode(plain, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  // ── Méthode commune : déchiffrer un BoxItem ───────────────
  // Retourne null si le nom n'est pas chiffré
  DecryptedItemName? decryptItemName(String encName, bool isFolder) {
    if (isFolder) {
      final plain = decryptDirectory(encName);
      if (plain == null || plain == encName) return null;
      return DecryptedItemName(originalName: plain, dateMs: null);
    } else {
      final plain = decryptFileName(encName);
      if (plain == null) return null;
      final dateMs = decryptFileDateMs(encName);
      return DecryptedItemName(originalName: plain, dateMs: dateMs);
    }
  }
}

class DecryptedItemName {
  final String originalName;
  final int?   dateMs;

  const DecryptedItemName({
    required this.originalName,
    required this.dateMs,
  });

  String? get modifiedAt => dateMs != null
      ? DateTime.fromMillisecondsSinceEpoch(dateMs!, isUtc: true)
            .toIso8601String()
      : null;
}

// lib/services/obfuscation.dart
import 'dart:convert';
import 'constants.dart';

class ObfuscationKey {
  static String obfuscate(String plain) {
    final raw = utf8.encode(plain);
    final key = BoxConstants.obfKey;
    final xored = List<int>.generate(
      raw.length,
      (i) => raw[i] ^ key[i % key.length],
    );
    return base64Url.encode(xored).replaceAll('=', '');
  }

  static String deobfuscate(String obfuscated) {
    try {
      final padded = obfuscated.padRight(
        obfuscated.length + (4 - obfuscated.length % 4) % 4,
        '=',
      );
      final raw = base64Url.decode(padded);
      final key = BoxConstants.obfKey;
      final plain = List<int>.generate(
        raw.length,
        (i) => raw[i] ^ key[i % key.length],
      );
      return utf8.decode(plain);
    } catch (_) {
      return '';
    }
  }
}

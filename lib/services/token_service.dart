// lib/services/token_service.dart
//
// Persistance locale des tokens OAuth2 Box.
//
// Stratégie de déconnexion fiable sur desktop Windows :
// Flutter ne déclenche pas toujours didChangeAppLifecycleState(detached)
// quand on ferme la fenêtre via la croix. On utilise un flag "session active"
// écrit au démarrage et effacé proprement à la déconnexion.
// Si au prochain lancement le flag est encore présent → la fermeture
// précédente était anormale → on supprime les tokens (déconnexion forcée).

import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/token_data.dart';

class TokenService {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _keyTokens        = 'pulse_tokens';
  static const _keyUser          = 'pulse_user';
  static const _keyClient        = 'pulse_client';
  static const _keyPassword      = 'pulse_dbpw';
  static const _keySessionActive = 'pulse_session_active';

  // ── Session guard ─────────────────────────────────────────
  //
  // Appelé au démarrage de l'app. Si le flag était déjà positionné,
  // la session précédente ne s'est pas terminée proprement (crash ou
  // fermeture brutale sur Windows) → effacer les tokens pour forcer
  // la reconnexion.

  Future<void> checkAndMarkSession() async {
    final alreadyActive = await _storage.read(key: _keySessionActive);
    if (alreadyActive == 'true') {
      // Fermeture anormale précédente → déconnecter
      await clearTokens();
    }
    // Marquer la session comme active
    await _storage.write(key: _keySessionActive, value: 'true');
  }

  /// Appelé à la déconnexion propre — retire le flag de session active.
  Future<void> clearSessionFlag() async {
    await _storage.delete(key: _keySessionActive);
  }

  // ── Tokens OAuth2 ────────────────────────────────────────

  Future<void> saveTokens(TokenData data) async {
    await _storage.write(key: _keyTokens, value: jsonEncode(data.toJson()));
  }

  Future<TokenData?> loadTokens() async {
    final raw = await _storage.read(key: _keyTokens);
    if (raw == null) return null;
    try {
      return TokenData.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> clearTokens() async {
    await _storage.delete(key: _keyTokens);
    await _storage.delete(key: _keyUser);
  }

  Future<bool> isLoggedIn() async {
    final t = await loadTokens();
    return t != null && t.accessToken.isNotEmpty;
  }

  // ── Utilisateur ───────────────────────────────────────────

  Future<void> saveUserInfo(BoxUserInfo user) async {
    await _storage.write(key: _keyUser, value: jsonEncode(user.toJson()));
  }

  Future<BoxUserInfo?> loadUserInfo() async {
    final raw = await _storage.read(key: _keyUser);
    if (raw == null) return null;
    try {
      return BoxUserInfo.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  // ── Client actif ─────────────────────────────────────────

  Future<void> saveClientInfo(Map<String, String> info) async {
    await _storage.write(key: _keyClient, value: jsonEncode(info));
  }

  Future<Map<String, String>?> loadClientInfo() async {
    final raw = await _storage.read(key: _keyClient);
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as Map<String, dynamic>)
          .map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return null;
    }
  }

  // ── Mot de passe BDD ─────────────────────────────────────

  Future<void> saveDbPassword(String pw) async {
    await _storage.write(key: _keyPassword, value: pw);
  }

  Future<String?> loadDbPassword() async {
    return _storage.read(key: _keyPassword);
  }

  Future<void> clearDbPassword() async {
    await _storage.delete(key: _keyPassword);
  }

  // ── Dossiers locaux par connexion (fallback léger) ────────
  //
  // Stockage indépendant de la base de connexions chiffrée : permet
  // aux connexions "builtin" (jamais enregistrées en base tant que
  // l'utilisateur n'a pas déverrouillé/créé la BDD) de conserver
  // leurs dossiers locaux configurés dans la vue double panneau.

  static String _folderKey(String connectionName) =>
      'local_folders_${connectionName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';

  Future<void> saveLocalFolders(
    String connectionName, {
    required String folder1,
    required String folder2,
  }) async {
    await _storage.write(
      key:   _folderKey(connectionName),
      value: jsonEncode({'folder1': folder1, 'folder2': folder2}),
    );
  }

  /// Retourne (folder1, folder2), chaînes vides si rien de mémorisé.
  Future<(String, String)> loadLocalFolders(String connectionName) async {
    try {
      final raw = await _storage.read(key: _folderKey(connectionName));
      if (raw == null) return ('', '');
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return (m['folder1'] as String? ?? '', m['folder2'] as String? ?? '');
    } catch (_) {
      return ('', '');
    }
  }
}

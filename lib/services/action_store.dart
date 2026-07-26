// lib/services/action_store.dart
// Persistance locale des actions sélectionnées par connexion.
// Stocké dans flutter_secure_storage (JSON par connectionName).

import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/sync_status.dart';

class ActionStore {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static String _key(String connectionName) =>
      'actions_${connectionName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';

  /// Charger les actions pour une connexion
  Future<Map<String, ItemAction>> load(String connectionName) async {
    try {
      final raw = await _storage.read(key: _key(connectionName));
      if (raw == null) return {};
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return map.map((k, v) => MapEntry(
        k,
        ItemAction.values.firstWhere(
          (a) => a.name == v,
          orElse: () => ItemAction.none,
        ),
      ));
    } catch (_) {
      return {};
    }
  }

  /// Sauvegarder les actions (itemId → action)
  Future<void> save(
    String connectionName,
    Map<String, ItemAction> actions,
  ) async {
    final map = actions
        .map((k, v) => MapEntry(k, v.name));
    await _storage.write(
      key:   _key(connectionName),
      value: jsonEncode(map),
    );
  }

  /// Effacer les actions d'une connexion
  Future<void> clear(String connectionName) async {
    await _storage.delete(key: _key(connectionName));
  }

  // ── Actions de la vue double panneau (par chemin partagé) ─

  static String _dualKey(String connectionName) =>
      'dual_actions_${connectionName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';

  static String _pathKey(List<String> sharedPath) =>
      sharedPath.isEmpty ? '__root__' : sharedPath.join('/');

  /// Charge les actions mémorisées pour le dossier courant (identifié
  /// par son chemin partagé) de la vue double panneau.
  Future<Map<String, String>> loadDualActions(
    String connectionName,
    List<String> sharedPath,
  ) async {
    try {
      final raw = await _storage.read(key: _dualKey(connectionName));
      if (raw == null) return {};
      final all = jsonDecode(raw) as Map<String, dynamic>;
      final forPath = all[_pathKey(sharedPath)] as Map<String, dynamic>?;
      if (forPath == null) return {};
      return forPath.map((k, v) => MapEntry(k, v as String));
    } catch (_) {
      return {};
    }
  }

  /// Sauvegarde les actions du dossier courant, en conservant celles
  /// des autres dossiers déjà mémorisées pour cette connexion.
  Future<void> saveDualActions(
    String connectionName,
    List<String> sharedPath,
    Map<String, String> actions,
  ) async {
    try {
      final key = _dualKey(connectionName);
      final raw = await _storage.read(key: key);
      final all = raw != null
          ? Map<String, dynamic>.from(jsonDecode(raw) as Map<String, dynamic>)
          : <String, dynamic>{};

      final pathKey = _pathKey(sharedPath);
      if (actions.isEmpty) {
        all.remove(pathKey);
      } else {
        all[pathKey] = actions;
      }
      await _storage.write(key: key, value: jsonEncode(all));
    } catch (_) {}
  }

  /// Efface toutes les actions de la vue double panneau pour une connexion.
  Future<void> clearDualActions(String connectionName) async {
    await _storage.delete(key: _dualKey(connectionName));
  }
}

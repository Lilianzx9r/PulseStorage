// lib/models/sync_status.dart
// Statut de comparaison d'un item Box ↔ disque local

import 'package:flutter/material.dart';

enum SyncStatus {
  /// Fichier identique des deux côtés (même hash/taille)
  synced,
  /// Présent uniquement sur Box
  boxOnly,
  /// Présent uniquement sur le disque local
  localOnly,
  /// Présent des deux côtés mais différent (taille ou hash)
  different,
  /// Non comparé (dossier, ou comparaison non effectuée)
  unknown,
}

extension SyncStatusIcon on SyncStatus {
  String get emoji {
    switch (this) {
      case SyncStatus.synced:    return '✅';
      case SyncStatus.boxOnly:   return '☁️';
      case SyncStatus.localOnly: return '💾';
      case SyncStatus.different: return '⚠️';
      case SyncStatus.unknown:   return '';
    }
  }

  String get label {
    switch (this) {
      case SyncStatus.synced:    return 'Synchronisé';
      case SyncStatus.boxOnly:   return 'Absent en local';
      case SyncStatus.localOnly: return 'Absent sur Box';
      case SyncStatus.different: return 'Différent';
      case SyncStatus.unknown:   return 'Non comparé';
    }
  }

  /// Couleur de fond pour le pastille d'icône (fond doux, lisible)
  Color get backgroundColor {
    switch (this) {
      case SyncStatus.synced:    return const Color(0xFFE8F5E9);
      case SyncStatus.boxOnly:   return const Color(0xFFFFEBEB);
      case SyncStatus.localOnly: return const Color(0xFFF3E8FF);
      case SyncStatus.different: return const Color(0xFFFFF8E1);
      case SyncStatus.unknown:   return const Color(0xFFF5F5F5);
    }
  }

  /// Couleur de bordure / accent (plus saturée que le fond)
  Color get accentColor {
    switch (this) {
      case SyncStatus.synced:    return const Color(0xFF2E7D32);
      case SyncStatus.boxOnly:   return const Color(0xFFC62828);
      case SyncStatus.localOnly: return const Color(0xFF6A1B9A);
      case SyncStatus.different: return const Color(0xFFF9A825);
      case SyncStatus.unknown:   return const Color(0xFFBDBDBD);
    }
  }
}

/// Action sélectionnée par l'utilisateur sur un item (cycle d'icônes)
enum ItemAction {
  none,
  open,       // Ouvrir le fichier (télécharger + ouvrir)
  download,   // Box → disque
  upload,     // disque → Box
  deleteBox,  // Supprimer sur Box
  rename,     // Renommer sur Box
  compare,    // Comparer
  transferBox, // Transférer vers autre compte Box
}

extension ItemActionIcon on ItemAction {
  String get emoji {
    switch (this) {
      case ItemAction.none:        return '';
      case ItemAction.open:        return '📂';
      case ItemAction.download:    return '⬇️';
      case ItemAction.upload:      return '⬆️';
      case ItemAction.deleteBox:   return '🗑️';
      case ItemAction.rename:      return '✏️';
      case ItemAction.compare:     return '🔍';
      case ItemAction.transferBox: return '🔄';
    }
  }

  String get label {
    switch (this) {
      case ItemAction.none:        return 'Aucune action';
      case ItemAction.open:        return 'Ouvrir';
      case ItemAction.download:    return 'Télécharger';
      case ItemAction.upload:      return 'Uploader';
      case ItemAction.deleteBox:   return 'Supprimer (Box)';
      case ItemAction.rename:      return 'Renommer (Box)';
      case ItemAction.compare:     return 'Comparer';
      case ItemAction.transferBox: return 'Transférer';
    }
  }
}

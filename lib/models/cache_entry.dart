// lib/models/cache_entry.dart
// Cache arborescent stocké sur Box (fichier __boxdrive_cache__.json)

import 'dart:convert';
import 'box_item.dart';

class CacheEntry {
  final String       id;
  final String       name;
  final String       type;        // 'file' | 'folder'
  final int          size;
  final String?      modifiedAt;
  final String?      sha1;
  final String?      encryptedBoxName;
  final List<CacheEntry> children; // sous-items (récursif)

  const CacheEntry({
    required this.id,
    required this.name,
    required this.type,
    this.size = 0,
    this.modifiedAt,
    this.sha1,
    this.encryptedBoxName,
    this.children = const [],
  });

  bool get isFolder => type == 'folder';

  factory CacheEntry.fromBoxItem(BoxItem item, {List<CacheEntry> children = const []}) {
    return CacheEntry(
      id:               item.id,
      name:             item.name,
      type:             item.type,
      size:             item.size,
      modifiedAt:       item.modifiedAt,
      sha1:             item.sha1,
      encryptedBoxName: item.encryptedBoxName,
      children:         children,
    );
  }

  BoxItem toBoxItem() => BoxItem(
    id:               id,
    name:             name,
    type:             type,
    size:             size,
    modifiedAt:       modifiedAt,
    sha1:             sha1,
    encryptedBoxName: encryptedBoxName,
  );

  Map<String, dynamic> toJson() => {
    'id':   id,
    'name': name,
    'type': type,
    'size': size,
    if (modifiedAt       != null) 'modified_at':        modifiedAt,
    if (sha1             != null) 'sha1':               sha1,
    if (encryptedBoxName != null) 'encrypted_box_name': encryptedBoxName,
    if (children.isNotEmpty)      'children':           children.map((c) => c.toJson()).toList(),
  };

  /// Construit un CacheEntry depuis du JSON. Défensif : si `type`
  /// est absent ou invalide (ancien format de cache, fichier corrompu),
  /// déduit le type depuis la présence d'enfants plutôt que de planter
  /// silencieusement sur toute l'arborescence.
  factory CacheEntry.fromJson(Map<String, dynamic> j) {
    final rawType = j['type'];
    final children = (j['children'] as List<dynamic>? ?? [])
        .map((e) => CacheEntry.fromJson(e as Map<String, dynamic>))
        .toList();

    String type;
    if (rawType == 'file' || rawType == 'folder') {
      type = rawType as String;
    } else {
      // Format corrompu/ancien : déduire depuis le contexte plutôt
      // que de tout afficher comme dossier par défaut.
      type = children.isNotEmpty ? 'folder' : 'file';
    }

    return CacheEntry(
      id:               j['id']   as String? ?? '',
      name:             j['name'] as String? ?? '?',
      type:             type,
      size:             (j['size'] as num?)?.toInt() ?? 0,
      modifiedAt:       j['modified_at']        as String?,
      sha1:             j['sha1']               as String?,
      encryptedBoxName: j['encrypted_box_name'] as String?,
      children:         children,
    );
  }
}

class BoxCache {
  static const fileName       = '__pulsestorage_cache__.json';
  static const fileNameEnc    = '__pulsestorage_cache_enc__.json';
  static const maxDirectLevel = 3; // niveaux stockés explicitement

  final DateTime         generatedAt;
  final List<CacheEntry> roots;       // contenu de root (niveau 1)
  final int              totalFiles;
  final int              totalBytes;

  const BoxCache({
    required this.generatedAt,
    required this.roots,
    required this.totalFiles,
    required this.totalBytes,
  });

  String toJsonString() => jsonEncode({
    'generated_at': generatedAt.toIso8601String(),
    'total_files':  totalFiles,
    'total_bytes':  totalBytes,
    'roots':        roots.map((r) => r.toJson()).toList(),
  });

  factory BoxCache.fromJsonString(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    return BoxCache(
      generatedAt: DateTime.parse(j['generated_at'] as String),
      totalFiles:  (j['total_files']  as num?)?.toInt() ?? 0,
      totalBytes:  (j['total_bytes']  as num?)?.toInt() ?? 0,
      roots: (j['roots'] as List<dynamic>? ?? [])
          .map((e) => CacheEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// Trouve les enfants d'un dossier dans le cache
  List<CacheEntry>? childrenOf(String folderId) {
    return _find(roots, folderId);
  }

  List<CacheEntry>? _find(List<CacheEntry> entries, String id) {
    for (final e in entries) {
      if (e.id == id) return e.children;
      if (e.isFolder && e.children.isNotEmpty) {
        final found = _find(e.children, id);
        if (found != null) return found;
      }
    }
    return null;
  }

  String get sizeLabel {
    if (totalBytes < 1024)             return '$totalBytes o';
    if (totalBytes < 1024 * 1024)     return '${(totalBytes / 1024).toStringAsFixed(1)} Ko';
    if (totalBytes < 1024 * 1024 * 1024)
      return '${(totalBytes / (1024 * 1024)).toStringAsFixed(1)} Mo';
    return '${(totalBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} Go';
  }
}

// lib/services/cache_service.dart
//
// Cache arborescent stocké UNIQUEMENT sur Box (fichier JSON côté serveur).
// - Chargé depuis Box au démarrage → arbre affiché instantanément
// - Mis à jour sur Box après chaque modification serveur (upload/delete/rename)
// - Jamais stocké localement (pas de persistance locale → toujours à jour
//   par rapport au serveur au prochain lancement)
// - Les fichiers locaux sont réévalués à chaque connexion (comparaison live)

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import '../models/box_item.dart';
import '../models/cache_entry.dart';
import 'auth_service.dart';
import 'constants.dart';
import 'crypto_service.dart';

class CacheService {
  final Dio           _dio;
  final AuthService   _auth;
  final CryptoService _crypto;

  /// Cache en mémoire : folderId → liste d'entrées
  final Map<String, List<CacheEntry>> _folderCache = {};
  String?   _cacheFileId;
  bool      _dirty    = false;
  DateTime? _lastSave;

  // Délai minimum entre deux sauvegardes Box (évite les 409)
  static const _saveThrottle = Duration(seconds: 5);

  CacheService({
    required Dio           dio,
    required AuthService   auth,
    required CryptoService crypto,
  })  : _dio    = dio,
        _auth   = auth,
        _crypto = crypto;

  bool get hasCache   => _folderCache.isNotEmpty;
  bool get needsRefresh => _dirty;

  List<CacheEntry>? cachedChildren(String folderId) =>
      _folderCache[folderId];

  bool isCached(String folderId) =>
      _folderCache.containsKey(folderId);

  // ── Chargement depuis Box ─────────────────────────────────

  Future<bool> loadFromBox() async {
    try {
      final token = await _auth.ensureValidToken();
      final resp  = await _dio.get(
        '${BoxConstants.apiBase}/folders/0/items',
        queryParameters: {'fields': 'id,name,type,size', 'limit': 100},
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      for (final e in (resp.data['entries'] as List<dynamic>? ?? [])) {
        if ((e['name'] as String?) == BoxCache.fileName) {
          _cacheFileId = e['id'] as String;
          final bytes  = await _downloadRaw(_cacheFileId!);
          _deserialize(utf8.decode(bytes));
          _dirty = false;

          // Vérifier que le cache n'est pas corrompu
          if (_isCacheCorrupted()) {
            _folderCache.clear();
            _dirty = true;
            return false;
          }
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  // ── Indexation lazy niveau par niveau ────────────────────

  Future<List<CacheEntry>> indexFolder(
    String folderId, {
    int    depth    = 0,
    int    maxDepth = 2,
    void Function(String decryptedName, int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return [];
    if (_folderCache.containsKey(folderId)) return _folderCache[folderId]!;

    final counter = _GlobalCounter();
    await _countRecursive(folderId, depth, maxDepth, counter);
    onProgress?.call('', 0, counter.total);

    final entries = await _indexRecursive(
      folderId:    folderId,
      depth:       0,
      maxDepth:    maxDepth,
      counter:     counter,
      onProgress:  onProgress,
      isCancelled: isCancelled,
    );

    _dirty = true;
    await _saveThrottled();
    return entries;
  }

  Future<void> _countRecursive(
    String folderId, int depth, int maxDepth, _GlobalCounter counter,
  ) async {
    try {
      final items = await _listFolder(folderId);
      counter.total += items.length;
      if (depth < maxDepth) {
        for (final item in items) {
          if (item.isFolder) await _countRecursive(item.id, depth+1, maxDepth, counter);
        }
      }
    } catch (_) {}
  }

  Future<List<CacheEntry>> _indexRecursive({
    required String   folderId,
    required int      depth,
    required int      maxDepth,
    required _GlobalCounter counter,
    void Function(String, int, int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return [];

    final items   = await _listFolder(folderId);
    final entries = <CacheEntry>[];

    for (final item in items) {
      if (isCancelled?.call() == true) break;
      final displayName = _decryptName(item);
      onProgress?.call(displayName, counter.done, counter.total);

      if (item.isFile) {
        entries.add(CacheEntry.fromBoxItem(item));
        counter.done++;
        onProgress?.call(displayName, counter.done, counter.total);
      } else {
        List<CacheEntry> children = [];
        if (depth < maxDepth) {
          children = await _indexRecursive(
            folderId:    item.id,
            depth:       depth + 1,
            maxDepth:    maxDepth,
            counter:     counter,
            onProgress:  onProgress,
            isCancelled: isCancelled,
          );
        }
        entries.add(CacheEntry.fromBoxItem(item, children: children));
        counter.done++;
        onProgress?.call(displayName, counter.done, counter.total);
      }
    }

    _folderCache[folderId] = entries;
    return entries;
  }

  String _decryptName(BoxItem item) {
    try {
      if (item.isFolder) {
        final plain = _crypto.decryptDirectory(item.name);
        return (plain != null && plain.isNotEmpty) ? plain : item.name;
      }
      return _crypto.decryptItemName(item.name, false)?.originalName ?? item.name;
    } catch (_) {
      return item.name;
    }
  }

  // ── Invalidation après modification serveur ───────────────
  //
  // Ces méthodes doivent être appelées après chaque opération
  // qui modifie le contenu du serveur Box.

  /// Invalide un dossier spécifique (après upload/delete/rename dans ce dossier).
  /// Marque un dossier comme indexé mais vide (évite la boucle infinie
  /// de tentatives si l'indexation échoue).
  void markEmpty(String folderId) {
    _folderCache[folderId] = [];
    _dirty = true;
  }

  /// Invalide un dossier après modification serveur et sauvegarde
  /// immédiatement sur Box (sans throttle) pour que les autres
  /// appareils voient la modification au prochain chargement.
  void invalidateFolder(String folderId) {
    _folderCache.remove(folderId);
    _dirty     = true;
    _lastSave  = null; // forcer la sauvegarde même si throttle actif
    unawaited(_saveToBox());
  }

  /// Invalide tout le cache et sauvegarde immédiatement.
  void invalidateAll() {
    _folderCache.clear();
    _dirty    = true;
    _lastSave = null;
    unawaited(_saveToBox());
  }

  // ── Stats ─────────────────────────────────────────────────

  int get totalFoldersCached => _folderCache.length;

  int get totalFilesCached {
    var n = 0;
    for (final v in _folderCache.values) n += _countFiles(v);
    return n;
  }

  int get totalBytesCached {
    var b = 0;
    for (final v in _folderCache.values) b += _sumBytes(v);
    return b;
  }

  String get sizeLabel {
    final b = totalBytesCached;
    if (b < 1024)                return '$b o';
    if (b < 1024 * 1024)        return '${(b/1024).toStringAsFixed(1)} Ko';
    if (b < 1024 * 1024 * 1024) return '${(b/(1024*1024)).toStringAsFixed(1)} Mo';
    return '${(b/(1024*1024*1024)).toStringAsFixed(2)} Go';
  }

  String get statsLabel =>
      '$totalFilesCached fichiers · $sizeLabel · '
      '$totalFoldersCached dossiers indexés';

  int _countFiles(List<CacheEntry> e) {
    var n = 0;
    for (final i in e) { if (!i.isFolder) n++; n += _countFiles(i.children); }
    return n;
  }

  int _sumBytes(List<CacheEntry> e) {
    var b = 0;
    for (final i in e) { b += i.size; b += _sumBytes(i.children); }
    return b;
  }

  // ── Sérialisation ─────────────────────────────────────────

  String _serialize() => jsonEncode({
    'generated_at': DateTime.now().toUtc().toIso8601String(),
    'folders': _folderCache.map(
      (k, v) => MapEntry(k, v.map((e) => e.toJson()).toList()),
    ),
  });

  void _deserialize(String json) {
    try {
      final data = jsonDecode(json) as Map<String, dynamic>;
      _folderCache.clear();
      final folders = data['folders'] as Map<String, dynamic>? ?? {};
      for (final e in folders.entries) {
        _folderCache[e.key] = (e.value as List<dynamic>)
            .map((x) => CacheEntry.fromJson(x as Map<String, dynamic>))
            .toList();
      }
    } catch (_) {}
  }

  bool _isCacheCorrupted() {
    if (_folderCache.isEmpty) return false;
    const fileLikeExt = {
      'pdf', 'doc', 'docx', 'xls', 'xlsx', 'jar', 'json', 'ini',
      'txt', 'jpg', 'jpeg', 'png', 'zip', 'php', 'js', 'log',
      'rar', '7z', 'mp3', 'mp4', 'csv', 'xml', 'yaml', 'yml',
    };
    var suspicious = 0;
    for (final entries in _folderCache.values) {
      for (final e in entries) {
        if (e.isFolder && e.children.isEmpty) {
          final dot = e.name.lastIndexOf('.');
          if (dot > 0) {
            final ext = e.name.substring(dot + 1).toLowerCase();
            if (fileLikeExt.contains(ext)) {
              if (++suspicious >= 2) return true;
            }
          }
        }
      }
    }
    return false;
  }

  // ── Sauvegarde Box (throttlée) ────────────────────────────

  Future<void> _saveThrottled() async {
    final now = DateTime.now();
    if (_lastSave != null &&
        now.difference(_lastSave!) < _saveThrottle) return;
    await forceSave();
  }

  Future<void> forceSave() async {
    if (!_dirty && _cacheFileId != null) return; // rien à sauvegarder
    await _saveToBox();
  }

  Future<void> _saveToBox() async {
    try {
      final bytes = Uint8List.fromList(utf8.encode(_serialize()));
      final token = await _auth.ensureValidToken();

      final attrJson = _cacheFileId != null
          ? '{"name":"${BoxCache.fileName}"}'
          : '{"name":"${BoxCache.fileName}","parent":{"id":"0"}}';
      final url = _cacheFileId != null
          ? '${BoxConstants.uploadUrl}/api/2.0/files/$_cacheFileId/content'
          : '${BoxConstants.uploadUrl}/api/2.0/files/content';

      final resp = await _dio.post(
        url,
        data: FormData.fromMap({
          'attributes': MultipartFile.fromString(
            attrJson,
            contentType: DioMediaType.parse('application/json'),
          ),
          'file': MultipartFile.fromBytes(bytes, filename: BoxCache.fileName),
        }),
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      if (_cacheFileId == null) {
        final entries = resp.data['entries'] as List<dynamic>? ?? [];
        if (entries.isNotEmpty) {
          _cacheFileId = entries.first['id'] as String?;
        }
      }
      _dirty    = false;
      _lastSave = DateTime.now();
    } catch (_) {}
  }

  // ── Listing Box ───────────────────────────────────────────

  Future<List<BoxItem>> _listFolder(String folderId) async {
    final token  = await _auth.ensureValidToken();
    final result = <BoxItem>[];
    var   offset = 0;
    while (true) {
      final resp = await _dio.get(
        '${BoxConstants.apiBase}/folders/$folderId/items',
        queryParameters: {
          'fields': 'id,name,type,size,modified_at,sha1',
          'limit':  100,
          'offset': offset,
        },
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final data    = resp.data as Map<String, dynamic>;
      final entries = data['entries'] as List<dynamic>? ?? [];
      for (final e in entries) {
        final name = (e['name'] as String?) ?? '';
        if (name != BoxCache.fileName) {
          result.add(BoxItem.fromJson(e as Map<String, dynamic>));
        }
      }
      final totalCount = (data['total_count'] as num?)?.toInt() ?? 0;
      if (result.length >= totalCount || entries.length < 100) break;
      offset += 100;
    }
    return result;
  }

  Future<Uint8List> _downloadRaw(String fileId) async {
    final token = await _auth.ensureValidToken();
    final resp  = await _dio.get(
      '${BoxConstants.apiBase}/files/$fileId/content',
      options: Options(
        headers:      {'Authorization': 'Bearer $token'},
        responseType: ResponseType.bytes,
      ),
    );
    return Uint8List.fromList(resp.data as List<int>);
  }

  /// Efface le cache en mémoire (appelé à la déconnexion).
  void clear() {
    _folderCache.clear();
    _cacheFileId = null;
    _dirty       = false;
    _lastSave    = null;
  }
}

class _GlobalCounter {
  int done  = 0;
  int total = 0;
}

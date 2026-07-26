// lib/providers/tree_provider.dart

import 'dart:async';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/box_item.dart';
import '../models/cache_entry.dart';
import '../models/sync_status.dart';
import '../models/tree_node.dart';
import '../services/action_store.dart';
import '../services/box_repository.dart';
import '../services/auth_exceptions.dart';
import '../services/cache_service.dart';
import '../services/crypto_repository.dart';
import '../services/crypto_service.dart';
import '../services/sync_service.dart'; // SyncStats
import 'app_providers.dart';

// ── Providers de services ─────────────────────────────────

final cacheServiceProvider = Provider<CacheService>((ref) => CacheService(
  dio:    ref.read(dioProvider),
  auth:   ref.read(authServiceProvider),
  crypto: ref.read(cryptoServiceProvider),
));

final syncServiceProvider  = Provider<SyncService>((ref)  => SyncService());
final actionStoreProvider  = Provider<ActionStore>((ref)   => ActionStore());

// ── État ──────────────────────────────────────────────────

/// Phase d'une tâche de fond en cours (affichée dans la barre de
/// progression de l'explorateur).
enum TaskPhase {
  loadingServerCache,   // téléchargement du cache JSON depuis Box
  generatingServerCache,// indexation Box + écriture du cache sur le serveur
  readingLocalFiles,    // lecture/comparaison du disque local
}

extension TaskPhaseLabel on TaskPhase {
  String get label {
    switch (this) {
      case TaskPhase.loadingServerCache:
        return 'Chargement du cache serveur';
      case TaskPhase.generatingServerCache:
        return 'Génération du cache serveur';
      case TaskPhase.readingLocalFiles:
        return 'Lecture des fichiers locaux';
    }
  }

  String get icon {
    switch (this) {
      case TaskPhase.loadingServerCache:    return '☁️';
      case TaskPhase.generatingServerCache: return '📝';
      case TaskPhase.readingLocalFiles:     return '💾';
    }
  }
}

class IndexingProgress {
  final TaskPhase phase;
  final String  currentFile;
  final int     done;
  final int     total;
  final String  folderName;

  const IndexingProgress({
    this.phase       = TaskPhase.generatingServerCache,
    this.currentFile = '',
    this.done        = 0,
    this.total       = 0,
    this.folderName  = '',
  });

  double get fraction => total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
  bool   get isActive => total > 0 || currentFile.isNotEmpty;
  String get label {
    final prefix = '${phase.icon} ${phase.label}';
    if (total > 0) {
      return '$prefix — ${(fraction * 100).toStringAsFixed(0)}% — $currentFile';
    }
    return currentFile.isEmpty ? '$prefix…' : '$prefix — $currentFile';
  }
}

/// Suivi d'un téléchargement / upload en cours, octet par octet.
/// Utilisé pour afficher une barre de progression avec %, taille
/// transférée et nom du fichier.
class TransferProgress {
  final String fileName;
  final int    bytesDone;
  final int    bytesTotal;
  final bool   isUpload; // true = upload, false = download

  const TransferProgress({
    required this.fileName,
    this.bytesDone  = 0,
    this.bytesTotal = 0,
    this.isUpload   = false,
  });

  double get fraction =>
      bytesTotal > 0 ? (bytesDone / bytesTotal).clamp(0.0, 1.0) : 0.0;

  String _fmt(int b) {
    if (b < 1024)             return '$b o';
    if (b < 1024 * 1024)     return '${(b / 1024).toStringAsFixed(0)} Ko';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} Mo';
  }

  String get label {
    final verb = isUpload ? 'Envoi' : 'Téléchargement';
    if (bytesTotal > 0) {
      return '$verb · $fileName · ${_fmt(bytesDone)} / ${_fmt(bytesTotal)} '
             '(${(fraction * 100).toStringAsFixed(0)}%)';
    }
    return '$verb · $fileName…';
  }
}

class TreeState {
  final List<TreeNode>      flatNodes;
  final bool                isLoading;
  final IndexingProgress?   indexing;   // null = pas d'indexation en cours
  final String              cacheInfo;
  final String?             statusMessage;
  final bool                statusIsError;
  final String              connectionName;
  final String              localFolder;
  final String              localFolder2;
  final bool                sessionExpired;
  final SyncStats           syncStats;   // statistiques globales de comparaison
  final TransferProgress?   transfer;    // téléchargement/upload en cours
  final String              searchQuery; // filtre de recherche ('' = aucun)

  const TreeState({
    this.flatNodes      = const [],
    this.isLoading      = false,
    this.indexing,
    this.cacheInfo      = '',
    this.statusMessage,
    this.statusIsError  = false,
    this.connectionName = '',
    this.localFolder    = '',
    this.localFolder2   = '',
    this.sessionExpired = false,
    this.syncStats      = const SyncStats(),
    this.transfer,
    this.searchQuery    = '',
  });

  bool get isIndexing => indexing != null;
  bool get isTransferring => transfer != null;
  bool get isSearching => searchQuery.isNotEmpty;
  bool get hasActions => flatNodes.any((n) => n.hasAction);

  TreeState copyWith({
    List<TreeNode>?     flatNodes,
    bool?               isLoading,
    IndexingProgress?   indexing,
    bool                clearIndexing = false,
    String?             cacheInfo,
    String?             statusMessage,
    bool                clearStatus   = false,
    bool?               statusIsError,
    String?             connectionName,
    String?             localFolder,
    String?             localFolder2,
    bool?               sessionExpired,
    SyncStats?          syncStats,
    TransferProgress?   transfer,
    bool                clearTransfer = false,
    String?             searchQuery,
    bool                clearSearch   = false,
  }) => TreeState(
    flatNodes:      flatNodes      ?? this.flatNodes,
    isLoading:      isLoading      ?? this.isLoading,
    indexing:       clearIndexing  ? null : (indexing ?? this.indexing),
    cacheInfo:      cacheInfo      ?? this.cacheInfo,
    statusMessage:  clearStatus    ? null : (statusMessage ?? this.statusMessage),
    statusIsError:  statusIsError  ?? this.statusIsError,
    connectionName: connectionName ?? this.connectionName,
    localFolder:    localFolder    ?? this.localFolder,
    localFolder2:   localFolder2   ?? this.localFolder2,
    sessionExpired: sessionExpired ?? this.sessionExpired,
    syncStats:      syncStats      ?? this.syncStats,
    transfer:       clearTransfer  ? null : (transfer ?? this.transfer),
    searchQuery:    clearSearch    ? ''   : (searchQuery ?? this.searchQuery),
  );
}

// ── Notifier ──────────────────────────────────────────────

class TreeNotifier extends StateNotifier<TreeState> {
  final CryptoRepository _crypto;
  final BoxRepository    _box;
  final CacheService     _cache;
  final SyncService      _sync;
  final ActionStore      _actions;
  final CryptoService    _cryptoSvc;

  final List<TreeNode> _roots = [];
  Timer? _tokenTimer;
  Timer? _inactivityTimer;
  bool   _initializing = false;  // garde contre les appels concurrents

  TreeNotifier(
    this._crypto,
    this._box,
    this._cache,
    this._sync,
    this._actions,
    this._cryptoSvc,
  ) : super(const TreeState());

  // ── Initialisation ────────────────────────────────────────

  Future<void> initialize({
    required String connectionName,
    required String localFolder,
    required String localFolder2,
  }) async {
    // Éviter les appels concurrents (ex: rebuild du widget)
    if (_initializing) return;
    // Si déjà initialisé avec la même connexion, ne pas relancer
    if (state.connectionName == connectionName &&
        state.flatNodes.isNotEmpty) return;
    _initializing = true;

    state = state.copyWith(
      connectionName: connectionName,
      localFolder:    localFolder,
      localFolder2:   localFolder2,
      isLoading:      true,
      cacheInfo:      'Chargement du cache…',
    );

    try {
      await _doInitialize(connectionName);
    } on SessionExpiredException catch (e) {
      _roots.clear();
      state = state.copyWith(
        isLoading:      false,
        clearIndexing:  true,
        flatNodes:      const [],
        sessionExpired: true,
        statusMessage:  '🔒 Session expirée : ${e.reason}',
        statusIsError:  true,
      );
      _initializing = false;
      return;
    } catch (e) {
      state = state.copyWith(
        isLoading:     false,
        clearIndexing: true,
        statusMessage: '❌ Erreur : $e',
        statusIsError: true,
      );
      _initializing = false;
      return;
    }

    _startTokenRefresh();
    _resetInactivityTimer();
    _initializing = false;
  }

  Future<void> _doInitialize(String connectionName) async {
    // ── Étape 1 : charger le cache existant depuis Box ────────
    state = state.copyWith(
      indexing: const IndexingProgress(
        phase:       TaskPhase.loadingServerCache,
        currentFile: 'Recherche du cache sur Box…',
      ),
    );

    final hasCached = await _cache.loadFromBox();

    if (hasCached) {
      state = state.copyWith(
        indexing: const IndexingProgress(
          phase:       TaskPhase.loadingServerCache,
          currentFile: 'Reconstruction de l\'arborescence…',
        ),
      );

      // Reconstruire l'arbre depuis le cache root (instantané)
      final rootEntries = _cache.cachedChildren('0') ?? [];
      _roots.clear();
      for (final e in rootEntries) {
        _roots.add(_entryToNode(e, 0, ''));
      }
      await _restoreActions(connectionName);
      state = state.copyWith(
        isLoading:     false,
        clearIndexing: true,
        flatNodes:     _buildFlat(),
        cacheInfo:     _cache.statsLabel,
      );

      // Lancer immédiatement la comparaison complète en arrière-plan :
      // injection locale + statuts de sync sur TOUT l'arbre chargé
      unawaited(_compareFullTree());
    } else {
      state = state.copyWith(isLoading: false, clearIndexing: true);
    }

    // ── Étape 2 : indexer si pas encore en cache ──────────────
    if (!_cache.isCached('0')) {
      final entries = await _indexFolder('0', folderName: 'Racine', depth: 0);
      _roots.clear();
      for (final e in entries) {
        _roots.add(_entryToNode(e, 0, ''));
      }
      await _restoreActions(connectionName);
      state = state.copyWith(
        clearIndexing: true,
        flatNodes:     _buildFlat(),
        cacheInfo:     _cache.statsLabel,
      );
      // Comparer après indexation fraîche aussi
      unawaited(_compareFullTree());
    }
  }

  /// Comparaison complète en arrière-plan :
  /// 1. Injection des fichiers/dossiers locaux manquants sur Box
  /// 2. Comparaison hash/taille pour tous les fichiers visibles
  /// 3. Mise à jour progressive de l'UI + stats globales
  Future<void> _compareFullTree() async {
    if (state.localFolder.isEmpty) return;
    if (_roots.isEmpty) return;

    // Compter le nombre total de fichiers à comparer pour la barre
    // de progression (parcours léger, sans I/O disque).
    final totalFiles = _countFilesRecursive(_roots);
    final counter    = _CompareCounter();

    if (mounted) {
      state = state.copyWith(
        indexing: IndexingProgress(
          phase:       TaskPhase.readingLocalFiles,
          currentFile: 'Démarrage de la comparaison…',
          done:        0,
          total:       totalFiles,
        ),
      );
    }

    // Injection + comparaison récursive avec mise à jour UI par dossier
    await _injectAndCompareRecursive(_roots, '', counter, totalFiles);

    final stats = _collectStats(_roots);
    if (mounted) {
      state = state.copyWith(
        clearIndexing: true,
        flatNodes:     _buildFlat(),
        syncStats:     stats,
        cacheInfo: '${_cache.statsLabel} · ✅${stats.synced} '
            '⚠️${stats.different} ☁️${stats.boxOnly} 💾${stats.localOnly}',
      );
    }
  }

  /// Compte récursivement le nombre de fichiers (pas les dossiers)
  /// déjà chargés en mémoire, pour dimensionner la barre de progression.
  int _countFilesRecursive(List<TreeNode> nodes) {
    var n = 0;
    for (final node in nodes) {
      if (node.isFile) n++;
      if (node.children.isNotEmpty) n += _countFilesRecursive(node.children);
    }
    return n;
  }

  /// Parcourt récursivement tous les nœuds, injecte les fichiers locaux
  /// et compare avec Box, puis rafraîchit l'UI après chaque dossier
  /// traité pour une progression visible immédiatement.
  Future<void> _injectAndCompareRecursive(
    List<TreeNode>   nodes,
    String           parentRelPath,
    _CompareCounter  counter,
    int              totalFiles,
  ) async {
    if (!mounted || state.localFolder.isEmpty) return;

    final localDir = parentRelPath.isEmpty
        ? state.localFolder
        : p.join(state.localFolder, parentRelPath);
    final folderLabel = parentRelPath.isEmpty ? 'Racine' : parentRelPath;

    // 1. Comparer chaque fichier Box contre le disque
    for (final node in nodes) {
      if (!mounted) return;
      if (node.isFile && !node.isLocalOnly) {
        node.syncStatus = await _sync.compareItem(node.item, localDir);
        counter.done++;
        state = state.copyWith(
          indexing: IndexingProgress(
            phase:       TaskPhase.readingLocalFiles,
            folderName:  folderLabel,
            currentFile: '$folderLabel/${node.item.name}',
            done:        counter.done,
            total:       totalFiles,
          ),
        );
      }
    }

    // 2. Injecter les items locaux-only à ce niveau
    state = state.copyWith(
      indexing: IndexingProgress(
        phase:       TaskPhase.readingLocalFiles,
        folderName:  folderLabel,
        currentFile: 'Lecture du disque : $folderLabel…',
        done:        counter.done,
        total:       totalFiles,
      ),
    );
    final existingNames = nodes.map((n) => n.item.name).toSet();
    final localEntries  = _sync.listLocalOnlyEntries(localDir, existingNames);

    for (final entity in localEntries) {
      if (!mounted) return;
      final name         = p.basename(entity.path);
      final isDir        = entity is Directory;
      final size         = isDir ? 0 : (entity as File).lengthSync();
      final childRelPath = parentRelPath.isEmpty ? name : '$parentRelPath/$name';

      String? modifiedAt;
      try { modifiedAt = entity.statSync().modified.toUtc().toIso8601String(); }
      catch (_) {}

      // Éviter les doublons si déjà injecté
      if (nodes.any((n) => n.item.name == name)) continue;

      final ext = name.contains('.') ? name.split('.').last : null;
      nodes.add(TreeNode(
        item: BoxItem(
          id:         'local::$childRelPath',
          name:       name,
          type:       isDir ? 'folder' : 'file',
          size:       size,
          modifiedAt: modifiedAt,
          extension:  ext,
        ),
        depth:       nodes.isEmpty ? 0 : nodes.first.depth,
        relPath:     childRelPath,
        isLocalOnly: true,
        localPath:   entity.path,
        syncStatus:  SyncStatus.localOnly,
      ));
    }

    // 3. Tri : dossiers avant fichiers
    nodes.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return a.item.name.toLowerCase().compareTo(b.item.name.toLowerCase());
    });

    // 4. Rafraîchir l'UI après traitement de ce niveau
    if (mounted) state = state.copyWith(flatNodes: _buildFlat());

    // 5. Récurser sur les sous-dossiers Box déjà chargés
    for (final node in List.of(nodes)) {
      if (!mounted) return;
      if (node.isFolder && !node.isLocalOnly && node.children.isNotEmpty) {
        await _injectAndCompareRecursive(
          node.children, node.relPath, counter, totalFiles,
        );
      }
    }
  }

  // ── Indexation lazy ───────────────────────────────────────

  Future<List<CacheEntry>> _indexFolder(
    String folderId, {
    required String folderName,
    required int    depth,
  }) async {
    // maxDepth : depuis le root on indexe 3 niveaux, sinon 1 seul
    final maxDepth = depth == 0 ? 2 : 0;

    state = state.copyWith(
      indexing: IndexingProgress(
        phase:       TaskPhase.generatingServerCache,
        folderName:  folderName,
        currentFile: 'Analyse de $folderName…',
        done:        0,
        total:       0,
      ),
    );

    List<CacheEntry> entries = [];
    try {
      entries = await _cache.indexFolder(
        folderId,
        depth:    0,
        maxDepth: maxDepth,
        onProgress: (decryptedName, done, total) {
          if (mounted) {
            state = state.copyWith(
              indexing: IndexingProgress(
                phase:       TaskPhase.generatingServerCache,
                folderName:  folderName,
                currentFile: decryptedName,
                done:        done,
                total:       total,
              ),
            );
          }
        },
      );
    } on SessionExpiredException {
      rethrow; // session morte → géré par initialize() / toggleFolder()
    } catch (e) {
      // En cas d'erreur, marquer le dossier comme vide dans le cache
      // pour éviter une boucle infinie de tentatives
      if (!_cache.isCached(folderId)) {
        _cache.markEmpty(folderId);
      }
      if (mounted) {
        state = state.copyWith(
          statusMessage: '❌ Indexation échouée : $e',
          statusIsError: true,
        );
      }
    }

    if (mounted) {
      state = state.copyWith(
        clearIndexing: true,
        cacheInfo:     _cache.statsLabel,
      );
    }

    return entries;
  }

  // ── Toggle dossier ────────────────────────────────────────

  Future<void> toggleFolder(String itemId) async {
    final node = _findNode(_roots, itemId);
    if (node == null || !node.isFolder) return;

    if (node.expanded) {
      node.expanded = false;
      state = state.copyWith(flatNodes: _buildFlat());
      return;
    }

    // Dossier présent UNIQUEMENT en local : lister le système de
    // fichiers directement, sans appel Box.
    if (node.isLocalOnly) {
      if (node.children.isEmpty) {
        node.children = _listLocalOnlyChildren(
          node.localPath ?? p.join(state.localFolder, node.relPath),
          node.relPath,
          node.depth + 1,
        );
      }
      node.expanded = true;
      state = state.copyWith(flatNodes: _buildFlat());
      return;
    }

    // Enfants déjà en mémoire → ré-injecter le local-only (peut avoir
    // changé depuis la dernière ouverture) puis juste expand
    if (node.children.isNotEmpty) {
      await _injectLocalOnly(node.children, node.relPath, node.depth + 1);
      node.expanded = true;
      state = state.copyWith(flatNodes: _buildFlat());
      _computeSyncForVisible();
      return;
    }

    // Chercher dans le cache en mémoire
    final cached = _cache.cachedChildren(itemId);
    if (cached != null) {
      node.children = cached.map((e) => _entryToNode(e, node.depth + 1, node.relPath)).toList();
      await _injectLocalOnly(node.children, node.relPath, node.depth + 1);
      node.expanded = true;
      state = state.copyWith(flatNodes: _buildFlat());
      _computeSyncForVisible();
      return;
    }

    // Pas encore indexé → indexer maintenant
    node.loading = true;
    state = state.copyWith(flatNodes: _buildFlat());

    try {
      final entries = await _indexFolder(
        itemId,
        folderName: node.item.name,
        depth:      node.depth + 1,
      );
      node.children = entries.map((e) => _entryToNode(e, node.depth + 1, node.relPath)).toList();
      await _injectLocalOnly(node.children, node.relPath, node.depth + 1);
      node.expanded = true;
      node.loading  = false;
      if (mounted) {
        state = state.copyWith(flatNodes: _buildFlat());
        _computeSyncForVisible();
      }
    } on SessionExpiredException catch (e) {
      node.loading = false;
      _roots.clear();
      state = state.copyWith(
        flatNodes:      const [],
        sessionExpired: true,
        statusMessage:  '🔒 Session expirée : ${e.reason}',
        statusIsError:  true,
      );
    } catch (e) {
      node.loading = false;
      state = state.copyWith(
        flatNodes:     _buildFlat(),
        statusMessage: '❌ Erreur indexation : $e',
        statusIsError: true,
      );
    }
  }

  // ── Arbre plat ────────────────────────────────────────────

  // _buildFlat accepte un query explicite pour éviter le race condition
  // (le copyWith n'est pas encore appliqué quand _buildFlat est appelé).
  List<TreeNode> _buildFlat({String? query}) {
    final q = (query ?? state.searchQuery).trim();
    if (q.isEmpty) {
      final flat = <TreeNode>[];
      _addFlat(_roots, flat);
      return flat;
    } else {
      final pattern = _buildPattern(q);
      final flat    = <TreeNode>[];
      _addFlattened(_roots, flat, pattern);
      return flat;
    }
  }

  void _addFlat(List<TreeNode> nodes, List<TreeNode> flat) {
    for (final n in nodes) {
      flat.add(n);
      if (n.isFolder && n.expanded && !n.loading) {
        _addFlat(n.children, flat);
      }
    }
  }

  // ── Recherche avec wildcards ──────────────────────────────

  /// Convertit un pattern utilisateur en RegExp.
  /// Sans wildcard explicite → recherche "contient" automatique.
  RegExp _buildPattern(String query) {
    final q = query.trim();
    if (q.isEmpty) return RegExp('.*');

    final buf = StringBuffer();
    for (var i = 0; i < q.length; i++) {
      final c = q[i];
      if (c == '*') {
        buf.write('.*');
      } else if (c == '?') {
        buf.write('.');
      } else {
        buf.write(RegExp.escape(c));
      }
    }

    // Pas de wildcard → "contient" implicite
    var pattern = buf.toString();
    if (!q.contains('*') && !q.contains('?')) {
      pattern = '.*$pattern.*';
    }

    return RegExp(pattern, caseSensitive: false);
  }

  /// Retourne true si le nœud ou l'un de ses descendants (récursivement,
  /// y compris dans les dossiers repliés) correspond au pattern.
  bool _nodeMatches(TreeNode node, RegExp pattern) {
    if (pattern.hasMatch(node.item.name)) return true;
    for (final child in node.children) {
      if (_nodeMatches(child, pattern)) return true;
    }
    return false;
  }

  /// Liste plate en mode recherche : dossiers parents inclus comme
  /// contexte, enfants correspondants listés récursivement.
  void _addFlattened(List<TreeNode> nodes, List<TreeNode> flat, RegExp pattern) {
    for (final n in nodes) {
      if (!_nodeMatches(n, pattern)) continue;
      flat.add(n);
      if (n.isFolder && n.children.isNotEmpty) {
        _addFlattened(n.children, flat, pattern);
      }
    }
  }

  void setSearch(String query) {
    // Passer le query à _buildFlat directement pour éviter le race condition
    final newFlat = _buildFlat(query: query);
    state = state.copyWith(
      searchQuery: query,
      clearSearch: query.isEmpty,
      flatNodes:   newFlat,
    );
  }

  void clearSearch() {
    final newFlat = _buildFlat(query: '');
    state = state.copyWith(clearSearch: true, flatNodes: newFlat);
  }

  // ── _entryToNode ──────────────────────────────────────────

  TreeNode _entryToNode(CacheEntry entry, int depth, String parentRelPath) {
    BoxItem item = entry.toBoxItem();

    // Helper : recalculer l'extension depuis n'importe quel nom
    String? _ext(String n) {
      final d = n.lastIndexOf('.');
      return (d > 0 && d < n.length - 1) ? n.substring(d + 1) : null;
    }

    try {
      final meta = _cryptoSvc.decryptItemName(entry.name, entry.isFolder);
      if (meta != null) {
        final decryptedName = meta.originalName;
        final newExt = _ext(decryptedName);
        item = item.copyWith(
          name:             decryptedName,
          modifiedAt:       meta.modifiedAt ?? item.modifiedAt,
          encryptedBoxName: entry.name,
          extension:        newExt,
          clearExtension:   newExt == null,
        );
      } else {
        // Nom non chiffré : recalculer quand même l'extension depuis le nom brut
        final rawExt = _ext(item.name);
        if (rawExt != null) item = item.copyWith(extension: rawExt);
      }
    } catch (_) {
      // Échec déchiffrement : recalculer depuis le nom brut
      final rawExt = _ext(item.name);
      if (rawExt != null) item = item.copyWith(extension: rawExt);
    }

    final relPath = parentRelPath.isEmpty ? item.name : '$parentRelPath/${item.name}';
    final node = TreeNode(item: item, depth: depth, relPath: relPath);
    if (entry.isFolder && entry.children.isNotEmpty) {
      node.children = entry.children
          .map((c) => _entryToNode(c, depth + 1, relPath))
          .toList();
    }
    return node;
  }

  // ── Expand / Collapse all ─────────────────────────────────

  void expandAll() {
    _setExpanded(_roots, true);
    state = state.copyWith(flatNodes: _buildFlat());
  }

  void collapseAll() {
    _setExpanded(_roots, false);
    state = state.copyWith(flatNodes: _buildFlat());
  }

  void _setExpanded(List<TreeNode> nodes, bool v) {
    for (final n in nodes) {
      if (n.isFolder && n.children.isNotEmpty) {
        n.expanded = v;
        _setExpanded(n.children, v);
      }
    }
  }

  // ── recomputeAllSyncStatus ────────────────────────────────

  Future<void> recomputeAllSyncStatus() async {
    if (state.localFolder.isEmpty) {
      state = state.copyWith(
        statusMessage: '⚠️ Aucun dossier local associé à cette connexion',
        statusIsError: true,
      );
      return;
    }
    state = state.copyWith(statusMessage: '🔍 Comparaison en cours…');
    await _compareRecursive(_roots);
    final stats = _collectStats(_roots);
    if (mounted) {
      state = state.copyWith(
        flatNodes:     _buildFlat(),
        syncStats:     stats,
        statusMessage: '✅ Comparaison terminée : ${stats.total} fichier(s)',
      );
    }
  }

  Future<void> _compareRecursive(List<TreeNode> nodes) async {
    for (final node in nodes) {
      if (node.isFile && !node.isLocalOnly) {
        final parentRel = p.dirname(node.relPath);
        final localDir  = (parentRel == '.' || parentRel.isEmpty)
            ? state.localFolder
            : p.join(state.localFolder, parentRel);
        node.syncStatus = await _sync.compareItem(node.item, localDir);
      }
      if (node.children.isNotEmpty) {
        await _compareRecursive(node.children);
      }
    }
  }

  // ── Cycle d'actions ───────────────────────────────────────

  void cycleAction(String itemId) {
    final node = _findNode(_roots, itemId);
    if (node == null) return;
    node.cycleAction();
    state = state.copyWith(flatNodes: _buildFlat());
    _saveActions();
  }

  void resetAction(String itemId) {
    final node = _findNode(_roots, itemId);
    if (node == null) return;
    node.resetAction();
    state = state.copyWith(flatNodes: _buildFlat());
    _saveActions();
  }

  void resetAllActions() {
    _resetAll(_roots);
    state = state.copyWith(flatNodes: _buildFlat());
    _saveActions();
  }

  void _resetAll(List<TreeNode> nodes) {
    for (final n in nodes) {
      n.selectedAction = ItemAction.none;
      _resetAll(n.children);
    }
  }

  // ── Exécution des actions ─────────────────────────────────

  Future<void> executeActions() async {
    final toExec = state.flatNodes.where((n) => n.hasAction).toList();
    if (toExec.isEmpty) return;

    for (final node in toExec) {
      node.actionRunning = true;
      state = state.copyWith(flatNodes: _buildFlat());
      try {
        switch (node.selectedAction) {
          case ItemAction.download:
            await _executeDownload(node);
            break;
          case ItemAction.upload:
            await _executeUpload(node);
            break;
          case ItemAction.deleteBox:
            await _executeDelete(node);
            break;
          case ItemAction.compare:
            await _executeCompare(node);
            break;
          case ItemAction.transferBox:
          case ItemAction.rename:
          case ItemAction.open:
          case ItemAction.none:
            break;
        }
        node.selectedAction = ItemAction.none;
      } catch (e) {
        state = state.copyWith(
          clearTransfer: true,
          statusMessage: '❌ ${node.item.name}: $e',
          statusIsError: true,
        );
      } finally {
        node.actionRunning = false;
      }
      state = state.copyWith(flatNodes: _buildFlat());
    }
    _saveActions();
    // Invalider le cache du dossier parent après modifications
    _cache.invalidateAll();
  }

  Future<void> _executeDownload(TreeNode node) async {
    final outDir = state.localFolder.isNotEmpty
        ? state.localFolder
        : await _defaultDownloadDir();

    void onBytes(int done, int total) {
      if (mounted) {
        state = state.copyWith(
          transfer: TransferProgress(
            fileName:   node.item.name,
            bytesDone:  done,
            bytesTotal: total,
            isUpload:   false,
          ),
        );
      }
    }

    try {
      if (node.isFolder) {
        await _crypto.downloadFolderRecursiveDecrypted(
          node.item.id,
          node.item.encryptedBoxName ?? node.item.name,
          outDir,
        );
      } else if (node.item.encryptedBoxName != null) {
        await _crypto.downloadDecrypted(
          node.item.id, node.item.encryptedBoxName!, outDir,
          onProgress: onBytes,
        );
      } else {
        await _box.downloadFile(
          node.item.id, node.item.name, outDir,
          onProgress: onBytes,
          modifiedAt: node.item.modifiedAt != null
              ? DateTime.tryParse(node.item.modifiedAt!)
              : null,
        );
      }
      state = state.copyWith(
        clearTransfer: true,
        statusMessage: '✅ ${node.item.name} téléchargé',
      );
    } catch (e) {
      state = state.copyWith(clearTransfer: true);
      rethrow;
    }
  }

  Future<void> _executeUpload(TreeNode node) async {
    if (node.isFolder) {
      await _uploadLocalFolderRecursive(node);
      return;
    }

    final localPath = node.localPath ??
        p.join(state.localFolder, node.relPath);
    final file = File(localPath);
    if (!file.existsSync()) {
      throw Exception('Fichier local introuvable : $localPath');
    }

    final parentBoxId = await _ensureBoxParent(node);
    final uploaded    = await _crypto.uploadEncrypted(file, parentBoxId);
    _cache.invalidateFolder(parentBoxId);

    if (node.isLocalOnly) {
      node.item = node.item.copyWith(
        id:               uploaded.id,
        encryptedBoxName: uploaded.name,
      );
      node.isLocalOnly = false;
    }
    node.syncStatus = SyncStatus.synced;
    state = state.copyWith(statusMessage: '✅ ${node.item.name} uploadé');
  }

  /// Garantit l'existence d'un dossier Box correspondant au PARENT de
  /// [node], en créant récursivement les dossiers manquants pour les
  /// ancêtres "local-only". Retourne l'ID Box du dossier parent.
  Future<String> _ensureBoxParent(TreeNode node) async {
    final parent = _findParent(_roots, node.item.id);
    if (parent == null) return '0'; // à la racine du compte Box

    if (!parent.isLocalOnly) return parent.item.id;

    // Le parent est lui-même local-only : créer son dossier sur Box
    final grandParentId = await _ensureBoxParent(parent);
    final created = await _crypto.createEncryptedFolder(
      parent.item.name,
      grandParentId,
    );
    parent.item = parent.item.copyWith(
      id:               created.id,
      encryptedBoxName: created.name,
    );
    parent.isLocalOnly = false;
    parent.syncStatus  = SyncStatus.synced;
    _cache.invalidateFolder(grandParentId);
    return created.id;
  }

  /// Upload récursif d'un dossier local-only (et de tout son contenu)
  /// vers Box, en créant les dossiers chiffrés au fur et à mesure.
  Future<void> _uploadLocalFolderRecursive(TreeNode folderNode) async {
    String boxFolderId;

    if (folderNode.isLocalOnly) {
      final parentBoxId = await _ensureBoxParent(folderNode);
      final created = await _crypto.createEncryptedFolder(
        folderNode.item.name,
        parentBoxId,
      );
      folderNode.item = folderNode.item.copyWith(
        id:               created.id,
        encryptedBoxName: created.name,
      );
      folderNode.isLocalOnly = false;
      folderNode.syncStatus  = SyncStatus.synced;
      _cache.invalidateFolder(parentBoxId);
      boxFolderId = created.id;
    } else {
      boxFolderId = folderNode.item.id;
    }

    final localPath = folderNode.localPath ??
        p.join(state.localFolder, folderNode.relPath);
    final dir = Directory(localPath);
    if (await dir.exists()) {
      await uploadDirectoryRecursive(dir, boxFolderId);
    }

    _cache.invalidateFolder(boxFolderId);
    // Forcer un re-scan de ce dossier à la prochaine ouverture
    folderNode.children = [];
    folderNode.expanded = false;
    folderNode.loading  = false;

    state = state.copyWith(
      statusMessage: '✅ ${folderNode.item.name} uploadé (dossier complet)',
    );
  }

  /// Upload récursif "bas niveau" : parcourt [dir] et envoie chaque
  /// fichier/sous-dossier vers le dossier Box [boxFolderId]. Public
  /// pour être réutilisé par le transfert entre panneaux (dual-pane).
  Future<void> uploadDirectoryRecursive(Directory dir, String boxFolderId) async {
    for (final entity in dir.listSync()) {
      final name = p.basename(entity.path);
      if (name.startsWith('.') || name.startsWith('__pulsestorage')) continue;

      if (entity is File) {
        await _crypto.uploadEncrypted(entity, boxFolderId);
      } else if (entity is Directory) {
        final sub = await _crypto.createEncryptedFolder(name, boxFolderId);
        await uploadDirectoryRecursive(entity, sub.id);
      }
    }
  }

  Future<void> _executeDelete(TreeNode node) async {
    if (node.isFolder) {
      await _box.deleteFolder(node.item.id);
    } else {
      await _box.deleteFile(node.item.id);
    }
    final parent = _findParent(_roots, node.item.id);
    _cache.invalidateFolder(parent?.item.id ?? '0');
    _removeNode(_roots, node.item.id);
    state = state.copyWith(
      flatNodes:     _buildFlat(),
      statusMessage: '✅ ${node.item.name} supprimé',
    );
  }

  Future<void> _executeCompare(TreeNode node) async {
    if (node.isLocalOnly) {
      // Pas d'équivalent Box : confirmer juste le statut local-only.
      node.syncStatus = SyncStatus.localOnly;
      state = state.copyWith(
        flatNodes:     _buildFlat(),
        statusMessage: '${node.item.name} : présent uniquement en local',
      );
      return;
    }
    final parentRel = p.dirname(node.relPath);
    final localDir  = (parentRel == '.' || parentRel.isEmpty)
        ? state.localFolder
        : p.join(state.localFolder, parentRel);
    final status = await _sync.compareItem(node.item, localDir);
    node.syncStatus = status;
    state = state.copyWith(
      flatNodes:     _buildFlat(),
      statusMessage: '${node.item.name} : ${status.label}',
    );
  }

  // ── Actions directes ──────────────────────────────────────

  Future<void> deleteItem(String itemId) async {
    final node = _findNode(_roots, itemId);
    if (node == null) return;
    node.actionRunning = true;
    state = state.copyWith(flatNodes: _buildFlat());
    try {
      if (node.isFolder) {
        await _box.deleteFolder(itemId);
      } else {
        await _box.deleteFile(itemId);
      }
      final parent = _findParent(_roots, itemId);
      _cache.invalidateFolder(parent?.item.id ?? '0');
      _removeNode(_roots, itemId);
      state = state.copyWith(
        flatNodes:     _buildFlat(),
        statusMessage: '✅ Supprimé',
      );
    } catch (e) {
      state = state.copyWith(
        statusMessage: '❌ Erreur : $e',
        statusIsError: true,
      );
    } finally {
      node.actionRunning = false;
      state = state.copyWith(flatNodes: _buildFlat());
    }
  }

  Future<void> renameItem(String itemId, String newName) async {
    final node = _findNode(_roots, itemId);
    if (node == null) return;
    node.actionRunning = true;
    state = state.copyWith(flatNodes: _buildFlat());
    try {
      await _box.renameItem(node.item, newName);
      final parent = _findParent(_roots, itemId);
      _cache.invalidateFolder(parent?.item.id ?? '0');
      state = state.copyWith(statusMessage: '✅ Renommé en $newName');
    } catch (e) {
      state = state.copyWith(
        statusMessage: '❌ Erreur : $e',
        statusIsError: true,
      );
    } finally {
      node.actionRunning = false;
      state = state.copyWith(flatNodes: _buildFlat());
    }
  }

  Future<void> downloadItem(String itemId) async {
    final node = _findNode(_roots, itemId);
    if (node == null) return;
    node.actionRunning = true;
    state = state.copyWith(flatNodes: _buildFlat());
    try {
      await _executeDownload(node);
    } catch (e) {
      state = state.copyWith(
        clearTransfer: true,
        statusMessage: '❌ Erreur : $e',
        statusIsError: true,
      );
    } finally {
      node.actionRunning = false;
      state = state.copyWith(flatNodes: _buildFlat());
    }
  }

  /// Télécharge un fichier dans le cache temporaire (sans toucher au
  /// dossier de sync local) et retourne son chemin local, pour
  // ── Vue à deux panneaux (comparaison / transfert) ─────────

  /// Charge le contenu d'un dossier pour un panneau indépendant
  /// (navigation séparée de l'arbre principal). Compare avec
  /// [localBase] si fourni et injecte les entrées locales-only.
  /// Retourne des TreeNode "détachés" — pas liés à _roots, donc sans
  /// impact sur l'expand/actions de la vue arborescente principale.
  Future<List<TreeNode>> loadPaneChildren(
    String folderId,
    String localBase,
  ) async {
    List<CacheEntry>? cached = _cache.cachedChildren(folderId);
    List<CacheEntry> entries;
    if (cached != null) {
      entries = cached;
    } else {
      entries = await _indexFolder(folderId, folderName: 'Dossier', depth: 1);
    }

    final nodes = entries.map((e) => _entryToNode(e, 0, '')).toList();

    if (localBase.isNotEmpty) {
      for (final n in nodes) {
        if (n.isFile) {
          n.syncStatus = await _sync.compareItem(n.item, localBase);
        }
      }
      final existingNames = nodes.map((n) => n.item.name).toSet();
      final localEntries   = _sync.listLocalOnlyEntries(localBase, existingNames);

      for (final entity in localEntries) {
        final name  = p.basename(entity.path);
        final isDir = entity is Directory;
        final size  = isDir ? 0 : (entity as File).lengthSync();
        String? modifiedAt;
        try { modifiedAt = entity.statSync().modified.toUtc().toIso8601String(); }
        catch (_) {}
        final ext = name.contains('.') ? name.split('.').last : null;

        nodes.add(TreeNode(
          item: BoxItem(
            id:         'local::$name',
            name:       name,
            type:       isDir ? 'folder' : 'file',
            size:       size,
            modifiedAt: modifiedAt,
            extension:  ext,
          ),
          depth:       0,
          relPath:     name,
          isLocalOnly: true,
          localPath:   entity.path,
          syncStatus:  SyncStatus.localOnly,
        ));
      }
    }

    nodes.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return a.item.name.toLowerCase().compareTo(b.item.name.toLowerCase());
    });
    return nodes;
  }

  /// Copie un élément d'un panneau vers l'autre :
  /// - fichier local-only → upload vers le dossier Box courant de l'autre panneau
  /// - fichier Box (présent ou différent) → téléchargement déchiffré vers
  ///   le dossier local courant de l'autre panneau
  /// Retourne un message de résultat à afficher.
  Future<String> transferBetweenPanes(
    TreeNode item, {
    required String destLocalFolder,
    required String destBoxFolderId,
  }) async {
    try {
      if (item.isFolder) {
        return await _transferFolderBetweenPanes(
          item,
          destLocalFolder: destLocalFolder,
          destBoxFolderId: destBoxFolderId,
        );
      }
      if (item.isLocalOnly) {
        if (item.localPath == null) return '❌ Chemin local introuvable.';
        final file = File(item.localPath!);
        if (!file.existsSync()) return '❌ Fichier local introuvable.';
        await _crypto.uploadEncrypted(file, destBoxFolderId);
        _cache.invalidateFolder(destBoxFolderId);
        return '✅ ${item.item.name} uploadé vers Box';
      } else {
        if (destLocalFolder.isEmpty) {
          return '⚠️ Aucun dossier local configuré pour l\'autre panneau.';
        }
        if (item.item.encryptedBoxName != null) {
          await _crypto.downloadDecrypted(
            item.item.id, item.item.encryptedBoxName!, destLocalFolder,
          );
        } else {
          await _box.downloadFile(
            item.item.id, item.item.name, destLocalFolder,
            modifiedAt: item.item.modifiedAt != null
                ? DateTime.tryParse(item.item.modifiedAt!)
                : null,
          );
        }
        return '✅ ${item.item.name} téléchargé en local';
      }
    } catch (e) {
      return '❌ Erreur de transfert : $e';
    }
  }

  /// Transfert RÉCURSIF d'un dossier entre deux panneaux :
  ///  - dossier local-only → upload récursif vers Box (crée les
  ///    sous-dossiers chiffrés au fur et à mesure)
  ///  - dossier Box → téléchargement déchiffré récursif vers le
  ///    dossier local de destination
  Future<String> _transferFolderBetweenPanes(
    TreeNode folder, {
    required String destLocalFolder,
    required String destBoxFolderId,
  }) async {
    if (folder.isLocalOnly) {
      if (folder.localPath == null) return '❌ Chemin local introuvable.';
      final dir = Directory(folder.localPath!);
      if (!dir.existsSync()) return '❌ Dossier local introuvable.';

      final created = await _crypto.createEncryptedFolder(
        folder.item.name, destBoxFolderId,
      );
      await uploadDirectoryRecursive(dir, created.id);
      _cache.invalidateFolder(destBoxFolderId);
      return '✅ Dossier "${folder.item.name}" uploadé (récursif) vers Box';
    } else {
      if (destLocalFolder.isEmpty) {
        return '⚠️ Aucun dossier local configuré pour l\'autre panneau.';
      }
      final encName = folder.item.encryptedBoxName ?? folder.item.name;
      final result = await _crypto.downloadFolderRecursiveDecrypted(
        folder.item.id, encName, destLocalFolder,
      );
      return result.hasErrors
          ? '⚠️ "${folder.item.name}" : ${result.doneFiles}/${result.totalFiles} '
            'fichier(s) téléchargés, ${result.errors.length} erreur(s)'
          : '✅ Dossier "${folder.item.name}" téléchargé (récursif, '
            '${result.doneFiles} fichier(s))';
    }
  }

  /// Supprime un élément Box de façon "autonome" — sans dépendre de
  /// _roots (utilisé par la vue double panneau, dont les TreeNode sont
  /// détachés de l'arbre principal). Invalide le cache du dossier
  /// parent pour refléter la modification au prochain chargement.
  Future<String> deleteBoxItemStandalone(
    TreeNode node, {
    required String parentFolderId,
  }) async {
    try {
      if (node.isLocalOnly) {
        return '⚠️ ${node.item.name} est un fichier local, pas sur Box.';
      }
      if (node.isFolder) {
        await _box.deleteFolder(node.item.id);
      } else {
        await _box.deleteFile(node.item.id);
      }
      _cache.invalidateFolder(parentFolderId);
      return '✅ ${node.item.name} supprimé sur Box';
    } catch (e) {
      return '❌ Erreur de suppression : $e';
    }
  }


  /// Télécharge un fichier dans le cache temporaire (sans toucher au
  /// dossier de sync local) et retourne son chemin local, pour
  /// l'ouvrir avec la visionneuse système (OpenFilex).
  /// Retourne null en cas d'erreur (message déjà posté dans le statut).
  Future<String?> previewItem(String itemId) async {
    final node = _findNode(_roots, itemId);
    if (node == null || node.isFolder) return null;

    node.actionRunning = true;
    state = state.copyWith(
      flatNodes: _buildFlat(),
      statusMessage: '👁️ Préparation de ${node.item.name}…',
      clearStatus: false,
    );

    try {
      final tmpDir  = await getTemporaryDirectory();
      final previewDir = p.join(tmpDir.path, 'pulsestorage_preview');
      await Directory(previewDir).create(recursive: true);

      void onBytes(int done, int total) {
        if (mounted) {
          state = state.copyWith(
            transfer: TransferProgress(
              fileName:   node.item.name,
              bytesDone:  done,
              bytesTotal: total,
              isUpload:   false,
            ),
          );
        }
      }

      File file;
      if (node.item.encryptedBoxName != null) {
        file = await _crypto.downloadDecrypted(
          node.item.id,
          node.item.encryptedBoxName!,
          previewDir,
          onProgress: onBytes,
        );
      } else {
        file = await _box.downloadFile(
          node.item.id,
          node.item.name,
          previewDir,
          onProgress: onBytes,
          modifiedAt: node.item.modifiedAt != null
              ? DateTime.tryParse(node.item.modifiedAt!)
              : null,
        );
      }

      state = state.copyWith(
        clearTransfer: true,
        statusMessage: '✅ ${node.item.name} prêt',
      );
      return file.path;
    } catch (e) {
      state = state.copyWith(
        clearTransfer: true,
        statusMessage: '❌ Aperçu impossible : $e',
        statusIsError: true,
      );
      return null;
    } finally {
      node.actionRunning = false;
      state = state.copyWith(flatNodes: _buildFlat());
    }
  }

  // ── Sync status (visible uniquement) ─────────────────────

  void _computeSyncForVisible() {
    if (state.localFolder.isEmpty) return;
    Future.microtask(() async {
      for (final node in state.flatNodes) {
        if (node.isFile && !node.isLocalOnly) {
          final parentRel = p.dirname(node.relPath);
          final localDir  = (parentRel == '.' || parentRel.isEmpty)
              ? state.localFolder
              : p.join(state.localFolder, parentRel);
          node.syncStatus = await _sync.compareItem(node.item, localDir);
        }
      }
      // Recalculer les stats globales
      final stats = _collectStats(_roots);
      if (mounted) {
        state = state.copyWith(
          flatNodes: _buildFlat(),
          syncStats: stats,
        );
      }
    });
  }

  SyncStats _collectStats(List<TreeNode> nodes) {
    var stats = const SyncStats();
    for (final node in nodes) {
      if (node.isFile) {
        final size = node.item.size;
        switch (node.syncStatus) {
          case SyncStatus.synced:
            stats = SyncStats(
              synced:        stats.synced + 1,
              different:     stats.different,
              boxOnly:       stats.boxOnly,
              localOnly:     stats.localOnly,
              totalSize:     stats.totalSize + size,
              boxOnlySize:   stats.boxOnlySize,
              localOnlySize: stats.localOnlySize,
            );
          case SyncStatus.different:
            stats = SyncStats(
              synced:        stats.synced,
              different:     stats.different + 1,
              boxOnly:       stats.boxOnly,
              localOnly:     stats.localOnly,
              totalSize:     stats.totalSize + size,
              boxOnlySize:   stats.boxOnlySize,
              localOnlySize: stats.localOnlySize,
            );
          case SyncStatus.boxOnly:
            stats = SyncStats(
              synced:        stats.synced,
              different:     stats.different,
              boxOnly:       stats.boxOnly + 1,
              localOnly:     stats.localOnly,
              totalSize:     stats.totalSize + size,
              boxOnlySize:   stats.boxOnlySize + size,
              localOnlySize: stats.localOnlySize,
            );
          case SyncStatus.localOnly:
            final lsize = (node.localPath != null &&
                File(node.localPath!).existsSync())
                ? File(node.localPath!).statSync().size : 0;
            stats = SyncStats(
              synced:        stats.synced,
              different:     stats.different,
              boxOnly:       stats.boxOnly,
              localOnly:     stats.localOnly + 1,
              totalSize:     stats.totalSize,
              boxOnlySize:   stats.boxOnlySize,
              localOnlySize: stats.localOnlySize + lsize,
            );
          case SyncStatus.unknown:
            break;
        }
      }
      final childStats = _collectStats(node.children);
      stats = stats + childStats;
    }
    return stats;
  }

  // ── Détection des fichiers/dossiers présents UNIQUEMENT en local ──

  /// Ajoute à [children] des nœuds synthétiques pour chaque entrée du
  /// dossier local correspondant à [relPath] qui n'a pas d'équivalent
  /// dans [children] (= absente de Box). Trie ensuite la liste
  /// (dossiers d'abord, ordre alphabétique).
  /// Fusionne le contenu d'un dossier Box avec le disque local.
  /// Pour chaque enfant Box : compare avec le disque → syncStatus.
  /// Ajoute ensuite les items présents UNIQUEMENT en local.
  Future<void> _injectLocalOnly(
    List<TreeNode> children,
    String         relPath,
    int            depth,
  ) async {
    if (state.localFolder.isEmpty) return;

    final localDir = relPath.isEmpty
        ? state.localFolder
        : p.join(state.localFolder, relPath);

    // 1. Comparer les items Box avec le disque local
    for (final node in children) {
      if (!node.isFile || node.isLocalOnly) continue;
      node.syncStatus = await _sync.compareItem(node.item, localDir);
    }

    // 2. Injecter les items présents uniquement en local
    //    (en excluant ceux déjà présents — éviter les doublons si
    //    cette méthode est appelée plusieurs fois sur les mêmes enfants)
    final existingNames = children.map((n) => n.item.name).toSet();
    final entries = _sync
        .listLocalOnlyEntries(localDir, existingNames)
        .where((e) => !existingNames.contains(p.basename(e.path)));

    for (final entity in entries) {
      final name         = p.basename(entity.path);
      final isDir        = entity is Directory;
      final size         = isDir ? 0 : (entity as File).lengthSync();
      final childRelPath = relPath.isEmpty ? name : '$relPath/$name';

      String? modifiedAt;
      try { modifiedAt = entity.statSync().modified.toUtc().toIso8601String(); }
      catch (_) {}

      children.add(TreeNode(
        item: BoxItem(
          id:         'local::$childRelPath',
          name:       name,
          type:       isDir ? 'folder' : 'file',
          size:       size,
          modifiedAt: modifiedAt,
        ),
        depth:       depth,
        relPath:     childRelPath,
        isLocalOnly: true,
        localPath:   entity.path,
        syncStatus:  SyncStatus.localOnly,
      ));
    }

    // 3. Tri : dossiers avant fichiers, puis alphabétique
    children.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return a.item.name.toLowerCase().compareTo(b.item.name.toLowerCase());
    });
  }

  /// Liste le contenu d'un dossier local-only (lazy, non récursif).
  List<TreeNode> _listLocalOnlyChildren(
    String fullLocalPath,
    String relPath,
    int    depth,
  ) {
    final result = <TreeNode>[];
    final dir = Directory(fullLocalPath);
    if (!dir.existsSync()) return result;

    try {
      for (final entity in dir.listSync()) {
        final name = p.basename(entity.path);
        if (name.startsWith('.') || name.startsWith('__pulsestorage')) continue;
        final isDir        = entity is Directory;
        final size         = isDir ? 0 : (entity as File).lengthSync();
        final childRelPath = relPath.isEmpty ? name : '$relPath/$name';

        String? modifiedAt;
        try { modifiedAt = entity.statSync().modified.toUtc().toIso8601String(); }
        catch (_) {}

        result.add(TreeNode(
          item: BoxItem(
            id:         'local::$childRelPath',
            name:       name,
            type:       isDir ? 'folder' : 'file',
            size:       size,
            modifiedAt: modifiedAt,
          ),
          depth:       depth,
          relPath:     childRelPath,
          isLocalOnly: true,
          localPath:   entity.path,
          syncStatus:  SyncStatus.localOnly,
        ));
      }
    } catch (_) {}

    result.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return a.item.name.toLowerCase().compareTo(b.item.name.toLowerCase());
    });
    return result;
  }
  // ── Persistance des actions ───────────────────────────────

  Future<void> _saveActions() async {
    if (state.connectionName.isEmpty) return;
    final map = <String, ItemAction>{};
    _collectActions(_roots, map);
    await _actions.save(state.connectionName, map);
  }

  void _collectActions(List<TreeNode> nodes, Map<String, ItemAction> map) {
    for (final n in nodes) {
      if (n.hasAction) map[n.item.id] = n.selectedAction;
      _collectActions(n.children, map);
    }
  }

  Future<void> _restoreActions(String connectionName) async {
    final saved = await _actions.load(connectionName);
    for (final e in saved.entries) {
      final node = _findNode(_roots, e.key);
      if (node != null) node.selectedAction = e.value;
    }
  }

  // ── Token refresh & inactivité ────────────────────────────

  void _startTokenRefresh() {
    _tokenTimer?.cancel();
    _tokenTimer = Timer.periodic(
      const Duration(minutes: 55),
      (_) async {
        try { await _box.getCurrentUser(); } catch (_) {}
      },
    );
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(
      const Duration(hours: 1),
      () {
        if (mounted) {
          state = state.copyWith(
            statusMessage: '⏰ Session expirée. Reconnectez-vous.',
            statusIsError: true,
          );
        }
      },
    );
  }

  void resetInactivity() => _resetInactivityTimer();

  // ── Statut ────────────────────────────────────────────────

  void setStatus(String msg, {bool isError = false}) =>
      state = state.copyWith(statusMessage: msg, statusIsError: isError);

  void clearStatus() =>
      state = state.copyWith(clearStatus: true);

  // ── Reset complet ─────────────────────────────────────────

  void reset() {
    _tokenTimer?.cancel();
    _inactivityTimer?.cancel();
    _roots.clear();
    _cache.clear(); // Vider le cache mémoire à la déconnexion
    state = const TreeState();
  }

  // ── Helpers ───────────────────────────────────────────────

  TreeNode? _findNode(List<TreeNode> nodes, String id) {
    for (final n in nodes) {
      if (n.item.id == id) return n;
      final f = _findNode(n.children, id);
      if (f != null) return f;
    }
    return null;
  }

  TreeNode? _findParent(List<TreeNode> nodes, String childId) {
    for (final n in nodes) {
      if (n.children.any((c) => c.item.id == childId)) return n;
      final f = _findParent(n.children, childId);
      if (f != null) return f;
    }
    return null;
  }

  bool _removeNode(List<TreeNode> nodes, String id) {
    for (var i = 0; i < nodes.length; i++) {
      if (nodes[i].item.id == id) { nodes.removeAt(i); return true; }
      if (_removeNode(nodes[i].children, id)) return true;
    }
    return false;
  }

  Future<String> _defaultDownloadDir() async {
    final home = Platform.isWindows
        ? Platform.environment['USERPROFILE'] ?? 'C:\\'
        : Platform.environment['HOME'] ?? '/tmp';
    return p.join(home, 'Downloads', 'PulseStorage');
  }

  @override
  void dispose() {
    _tokenTimer?.cancel();
    _inactivityTimer?.cancel();
    _cache.forceSave();
    super.dispose();
  }
}

final treeProvider =
    StateNotifierProvider<TreeNotifier, TreeState>((ref) => TreeNotifier(
  ref.read(cryptoRepositoryProvider),
  ref.read(boxRepositoryProvider),
  ref.read(cacheServiceProvider),
  ref.read(syncServiceProvider),
  ref.read(actionStoreProvider),
  ref.read(cryptoServiceProvider),
));

/// Compteur partagé pour suivre la progression de la comparaison
/// récursive Box ↔ disque local (voir _injectAndCompareRecursive).
class _CompareCounter {
  int done = 0;
}

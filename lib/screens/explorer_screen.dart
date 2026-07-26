// lib/screens/explorer_screen.dart
// Explorateur arborescent PulseStorage

import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/box_item.dart';
import '../models/sync_status.dart';
import '../models/tree_node.dart';
import '../providers/app_providers.dart';
import '../providers/tree_provider.dart'; // IndexingProgress
import '../services/sync_service.dart'; // SyncStats
import '../services/action_store.dart';
import '../services/connections_db.dart';
import 'login_screen.dart';

class ExplorerScreen extends ConsumerStatefulWidget {
  final String connectionName;
  final String localFolder;
  final String localFolder2;

  const ExplorerScreen({
    super.key,
    required this.connectionName,
    required this.localFolder,
    required this.localFolder2,
  });

  @override
  ConsumerState<ExplorerScreen> createState() => _ExplorerScreenState();
}

class _ExplorerScreenState extends ConsumerState<ExplorerScreen> {
  static const _blue = Color(0xFF0061D5);

  bool _initialized = false;
  bool _hasRequestedInitialFocus = false;
  bool _dualPane = false;

  // Deux panneaux INDÉPENDANTS : chacun peut être "Box" ou "Disque local",
  // choisi librement. Index 0 = gauche, 1 = droite.
  late List<_PaneUiState> _panes;
  bool _panesInitialized = false;

  // Chemin relatif PARTAGÉ entre les deux panneaux : naviguer dans un
  // dossier d'un côté fait naviguer l'autre côté au même sous-chemin
  // (résolu indépendamment dans sa propre racine Box ou disque).
  final List<String> _sharedPath = [];

  // Filtre "n'afficher que les éléments manquants d'un côté ou l'autre"
  bool _onlyMissing = false;

  // Transferts marqués (mémorisés) mais pas encore exécutés
  // Action sélectionnée par ligne fusionnée (cycle circulaire d'icônes)
  final Map<String, _RowActionKind> _rowActions = {};

  // Progression pendant l'exécution des actions (null = pas en cours)
  _RowActionProgress? _rowActionProgress;

  // Défilement clavier (flèches haut/bas, Page Up/Down)
  final ScrollController _scrollController = ScrollController();
  final FocusNode        _keyboardFocus    = FocusNode();
  static const double    _rowHeight        = 36.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_initialized) return;
      _initialized = true;
      ref.read(treeProvider.notifier).initialize(
        connectionName: widget.connectionName,
        localFolder:    widget.localFolder,
        localFolder2:   widget.localFolder2,
      );
      // Vue à deux panneaux activée par défaut à l'ouverture.
      _dualPane = true;
      _initPanesDefault().then((_) {
        if (mounted) {
          setState(() {});
          _loadBothPanes();
        }
      });
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  // ── Vue double panneau ─────────────────────────────────────

  void _toggleDualPane() {
    final turningOn = !_dualPane;
    if (turningOn && !_panesInitialized) {
      _initPanesDefault();
    }
    setState(() => _dualPane = turningOn);
    if (_dualPane) _loadBothPanes();
  }

  /// Initialise les deux panneaux par défaut :
  ///  - Gauche  = dossier local principal (ou secondaire si le
  ///    principal n'est pas configuré)
  ///  - Droite  = Box (serveur)
  /// Charge le lien Box↔local déjà mémorisé pour ce dossier, et
  /// propose de le définir s'il n'existe pas encore.
  Future<void> _initPanesDefault() async {
    _panesInitialized = true;

    // Résolution ROBUSTE des dossiers locaux : ne pas se fier
    // uniquement aux paramètres reçus du widget (qui peuvent être
    // vides selon le chemin d'entrée — connexion directe, reprise de
    // session, etc.). Toujours revérifier activement ici.
    var folder1 = widget.localFolder;
    var folder2 = widget.localFolder2;

    if (folder1.isEmpty && folder2.isEmpty) {
      final resolved = await _resolveLocalFoldersActively();
      folder1 = resolved.$1;
      folder2 = resolved.$2;
    }

    final useSecondary = folder1.isEmpty && folder2.isNotEmpty;
    final leftLocal      = useSecondary ? folder2 : folder1;
    final isSecondSlot    = useSecondary; // pour savoir quelle colonne de lien lire/écrire

    if (leftLocal.isEmpty) {
      // Aucun dossier local configuré : les deux panneaux restent Box
      // par défaut (rien à comparer sans dossier local).
      _panes = [_PaneUiState.box(), _PaneUiState.box()];
      return;
    }

    final linkedId = await _loadLinkedBoxFolderId(isSecondSlot);
    _panes = [
      _PaneUiState.local(leftLocal, linkedBoxRootId: linkedId ?? '0'),
      _PaneUiState.box(),
    ];

    // Si aucun lien n'a jamais été défini pour ce dossier, proposer
    // de le faire maintenant (racine Box par défaut, ou choisir un
    // dossier précis via un mini-navigateur).
    if (linkedId == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _promptLinkBoxFolder(0, isSecondSlot: isSecondSlot);
      });
    }
  }

  /// Recherche active des dossiers locaux de cette connexion, en
  /// dernier recours quand les paramètres reçus sont vides :
  ///  1. Déverrouille la BDD chiffrée avec le mot de passe mémorisé
  ///     si elle ne l'est pas encore (cas d'une session reprise sans
  ///     être repassé par l'écran de connexion).
  ///  2. Lit la connexion dans la BDD si accessible.
  ///  3. Sinon, replie sur le stockage léger indépendant.
  Future<(String, String)> _resolveLocalFoldersActively() async {
    try {
      final db = ref.read(connectionsDbProvider);
      await db.initialize();
      if (db.isLocked) {
        final savedPw = await ref.read(tokenServiceProvider).loadDbPassword();
        if (savedPw != null && savedPw.isNotEmpty) {
          await db.unlock(savedPw);
        }
      }
      if (!db.isLocked) {
        final conn = await db.get(widget.connectionName);
        if (conn != null &&
            (conn.localFolder.isNotEmpty || conn.localFolder2.isNotEmpty)) {
          return (conn.localFolder, conn.localFolder2);
        }
      }
    } catch (_) {}

    try {
      final tokenService = ref.read(tokenServiceProvider);
      return await tokenService.loadLocalFolders(widget.connectionName);
    } catch (_) {
      return ('', '');
    }
  }

  /// Charge l'ID du dossier Box déjà lié au dossier local principal
  /// ou secondaire de la connexion courante (null si jamais défini).
  Future<String?> _loadLinkedBoxFolderId(bool isSecondSlot) async {
    try {
      final db   = ref.read(connectionsDbProvider);
      final conn = await db.get(widget.connectionName);
      if (conn == null) return null;
      final link = isSecondSlot ? conn.boxLinkFolder2 : conn.boxLinkFolder1;
      return link.isEmpty ? null : link;
    } catch (_) {
      return null;
    }
  }

  /// Sauvegarde le lien dossier local ↔ dossier Box pour cette
  /// connexion, afin de le réutiliser aux prochaines ouvertures.
  Future<void> _saveLinkedBoxFolderId(bool isSecondSlot, String boxFolderId) async {
    try {
      final db   = ref.read(connectionsDbProvider);
      final conn = await db.get(widget.connectionName);
      if (conn == null) return;
      final updated = isSecondSlot
          ? conn.copyWith(boxLinkFolder2: boxFolderId)
          : conn.copyWith(boxLinkFolder1: boxFolderId);
      await db.upsert(updated);
    } catch (_) {}
  }

  /// Propose de lier un dossier local à un dossier Box précis : soit
  /// la racine Box (par défaut), soit un dossier choisi en parcourant
  /// l'arborescence Box dans un petit navigateur modal.
  void _promptLinkBoxFolder(int localPaneIndex, {required bool isSecondSlot}) {
    final pane = _panes[localPaneIndex];
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 40, height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(
              '🔗 Lier « ${pane.rootLabel} » à Box',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 6),
            Text(
              'À quel dossier Box ce dossier local correspond-il ? '
              'Ce choix est mémorisé pour les comparaisons et transferts.',
              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.home, color: Color(0xFF0061D5)),
              title: const Text('Racine Box'),
              onTap: () async {
                Navigator.pop(context);
                await _applyBoxLink(localPaneIndex, '0', isSecondSlot);
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_open, color: Color(0xFF0061D5)),
              title: const Text('Choisir un dossier précis…'),
              onTap: () async {
                Navigator.pop(context);
                final chosen = await _pickBoxFolderDialog();
                if (chosen != null) {
                  await _applyBoxLink(localPaneIndex, chosen, isSecondSlot);
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.close, color: Colors.grey),
              title: const Text('Plus tard (comparer depuis la racine)'),
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _applyBoxLink(int localPaneIndex, String boxFolderId, bool isSecondSlot) async {
    setState(() => _panes[localPaneIndex].linkedBoxRootId = boxFolderId);
    await _saveLinkedBoxFolderId(isSecondSlot, boxFolderId);
    await _loadBothPanes();
  }

  /// Petit navigateur modal en lecture seule pour choisir un dossier
  /// Box quelconque (utilisé pour lier un dossier local).
  Future<String?> _pickBoxFolderDialog() async {
    var currentId = '0';
    var currentName = 'Racine Box';
    final stack = <(String, String)>[('0', 'Racine Box')];

    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<List<TreeNode>> loadCurrent() =>
              ref.read(treeProvider.notifier).loadPaneChildren(currentId, '');

          return FractionallySizedBox(
            heightFactor: 0.7,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Center(
                    child: Container(
                      width: 40, height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.grey[300],
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '📁 $currentName',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ElevatedButton(
                        onPressed: () => Navigator.pop(ctx, currentId),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0061D5),
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('Choisir ce dossier'),
                      ),
                    ],
                  ),
                  if (stack.length > 1)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          stack.removeLast();
                          currentId   = stack.last.$1;
                          currentName = stack.last.$2;
                          setSheetState(() {});
                        },
                        icon:  const Icon(Icons.arrow_upward, size: 16),
                        label: const Text('Remonter'),
                      ),
                    ),
                  const Divider(),
                  Expanded(
                    child: FutureBuilder<List<TreeNode>>(
                      future: loadCurrent(),
                      builder: (_, snap) {
                        if (!snap.hasData) {
                          return const Center(child: CircularProgressIndicator());
                        }
                        final folders = snap.data!.where((n) => n.isFolder).toList();
                        if (folders.isEmpty) {
                          return const Center(
                            child: Text('Aucun sous-dossier',
                                style: TextStyle(color: Colors.grey)),
                          );
                        }
                        return ListView.builder(
                          itemCount: folders.length,
                          itemBuilder: (_, i) {
                            final f = folders[i];
                            return ListTile(
                              dense:   true,
                              leading: const Text('📁'),
                              title:   Text(f.item.name),
                              onTap: () {
                                stack.add((f.item.id, f.item.name));
                                currentId   = f.item.id;
                                currentName = f.item.name;
                                setSheetState(() {});
                              },
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _loadBothPanes() async {
    await _loadPane(0);
    await _loadPane(1);
    await _restoreDualActions();
  }

  /// Recharge les actions mémorisées pour le dossier courant (chemin
  /// partagé), en ne gardant que celles dont le nom existe encore
  /// parmi les lignes actuelles (évite les entrées obsolètes).
  Future<void> _restoreDualActions() async {
    final store = ActionStore();
    final saved = await store.loadDualActions(widget.connectionName, _sharedPath);
    if (saved.isEmpty) {
      if (_rowActions.isNotEmpty && mounted) setState(_rowActions.clear);
      return;
    }
    final validNames = _mergedRows.map((r) => r.name).toSet();
    final restored = <String, _RowActionKind>{};
    saved.forEach((name, kindStr) {
      if (!validNames.contains(name)) return;
      final kind = _RowActionKind.values.firstWhere(
        (k) => k.name == kindStr,
        orElse: () => _RowActionKind.none,
      );
      if (kind != _RowActionKind.none) restored[name] = kind;
    });
    if (mounted) {
      setState(() {
        _rowActions
          ..clear()
          ..addAll(restored);
      });
    }
  }

  /// Sauvegarde les actions actuelles pour le dossier courant.
  Future<void> _persistDualActions() async {
    final store = ActionStore();
    final map = _rowActions.map((k, v) => MapEntry(k, v.name));
    await store.saveDualActions(widget.connectionName, _sharedPath, map);
  }

  /// Change la source d'un panneau. Remet le chemin PARTAGÉ à la
  /// racine (les deux racines diffèrent, l'ancien chemin relatif n'a
  /// plus de sens).
  Future<void> _setPaneSource(int index, {required bool isBox, String? localRoot}) async {
    setState(() {
      _panes[index] = isBox ? _PaneUiState.box() : _PaneUiState.local(localRoot!);
      _sharedPath.clear();
    });
    await _loadBothPanes();
  }

  Future<void> _pickCustomFolder(int index) async {
    final path = await FilePicker.platform.getDirectoryPath();
    if (path == null) return;
    await _setPaneSource(index, isBox: false, localRoot: path);
  }

  TreeNode? _findChildByName(List<TreeNode> nodes, String name) {
    for (final n in nodes) {
      if (n.item.name == name) return n;
    }
    return null;
  }

  /// Charge le panneau [index] au chemin PARTAGÉ courant (_sharedPath),
  /// résolu indépendamment dans sa propre racine (Box ou disque local).
  /// Si le chemin n'existe pas de ce côté, le panneau affiche un état
  /// "introuvable" au lieu de planter — les deux structures peuvent
  /// diverger librement.
  Future<void> _loadPane(int index) async {
    final pane = _panes[index];
    setState(() {
      pane.loading  = true;
      pane.notFound = false;
    });

    final notifier = ref.read(treeProvider.notifier);
    List<TreeNode> items = [];
    var notFound = false;

    if (pane.isBox) {
      // Ancre de départ : si l'AUTRE panneau est Local et lié à un
      // dossier Box spécifique, partir de cette ancre plutôt que de
      // la racine Box — sinon partir de la racine ('0').
      final other = _panes[1 - index];
      final anchorId = (!other.isBox) ? other.linkedBoxRootId : '0';

      // Résoudre le chemin partagé depuis l'ancre en marchant nom par
      // nom (les dossiers Box sont identifiés par ID, pas par nom).
      var currentId = anchorId;
      for (final name in _sharedPath) {
        final children = await notifier.loadPaneChildren(currentId, '');
        final match = _findChildByName(children, name);
        if (match == null || !match.isFolder) { notFound = true; break; }
        currentId = match.item.id;
      }
      pane.resolvedBoxFolderId = notFound ? null : currentId;

      if (!notFound) {
        final compareLocal = other.isBox ? '' : other.resolvedLocalPath ?? '';
        items = await notifier.loadPaneChildren(currentId, compareLocal);
      }
    } else {
      final fullPath = _sharedPath.isEmpty
          ? pane.rootPath
          : p.joinAll([pane.rootPath, ..._sharedPath]);
      pane.resolvedLocalPath = fullPath;
      if (!Directory(fullPath).existsSync()) {
        notFound = true;
      } else {
        items = _listLocalDirectory(fullPath);
      }
    }

    if (!mounted) return;
    setState(() {
      pane.items    = items;
      pane.loading  = false;
      pane.notFound = notFound;
    });
  }

  List<TreeNode> _listLocalDirectory(String path) {
    final dir = Directory(path);
    if (!dir.existsSync()) return [];
    final result = <TreeNode>[];
    try {
      for (final entity in dir.listSync()) {
        final name = p.basename(entity.path);
        if (name.startsWith('.') || name.startsWith('__pulsestorage')) continue;
        final isDir = entity is Directory;
        final size  = isDir ? 0 : (entity is File ? entity.lengthSync() : 0);
        String? modifiedAt;
        try { modifiedAt = entity.statSync().modified.toUtc().toIso8601String(); }
        catch (_) {}
        final ext = name.contains('.') ? name.split('.').last : null;

        result.add(TreeNode(
          item: BoxItem(
            id:         'local::${entity.path}',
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
        ));
      }
    } catch (_) {}
    result.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return a.item.name.toLowerCase().compareTo(b.item.name.toLowerCase());
    });
    return result;
  }

  /// Navigation PARTAGÉE : ouvrir un dossier d'un côté fait avancer
  /// les DEUX panneaux au même sous-chemin relatif.
  void _sharedNavigateInto(TreeNode node) {
    if (!node.isFolder) return;
    _sharedPath.add(node.item.name);
    _loadBothPanes();
  }

  /// Fil d'ariane PARTAGÉ : index 0 = racine, index i = revenir aux
  /// i premiers segments du chemin.
  void _sharedNavigateToBreadcrumb(int index) {
    if (index >= _sharedPath.length) return;
    _sharedPath.removeRange(index, _sharedPath.length);
    _loadBothPanes();
  }

  Future<String> _copyLocalToLocal(String srcPath, String destDir) async {
    try {
      final srcEntity = FileSystemEntity.typeSync(srcPath);
      if (srcEntity == FileSystemEntityType.notFound) {
        return '❌ Élément source introuvable';
      }
      await Directory(destDir).create(recursive: true);

      if (srcEntity == FileSystemEntityType.directory) {
        final destPath = p.join(destDir, p.basename(srcPath));
        var fileCount = 0;
        await _copyDirectoryRecursive(Directory(srcPath), destPath, onFile: () => fileCount++);
        return '✅ Dossier "${p.basename(srcPath)}" copié ($fileCount fichier(s))';
      } else {
        final destPath = p.join(destDir, p.basename(srcPath));
        final srcFile  = File(srcPath);
        await srcFile.copy(destPath);
        // Préserver la date de modification du fichier source
        try {
          final mtime = await srcFile.lastModified();
          await File(destPath).setLastModified(mtime);
        } catch (_) {}
        return '✅ Copié vers $destDir';
      }
    } catch (e) {
      return '❌ Erreur de copie : $e';
    }
  }

  /// Copie récursive d'un dossier local vers un autre chemin local.
  Future<void> _copyDirectoryRecursive(
    Directory src,
    String    destPath, {
    required void Function() onFile,
  }) async {
    final destDir = Directory(destPath);
    await destDir.create(recursive: true);
    for (final entity in src.listSync()) {
      final name = p.basename(entity.path);
      if (name.startsWith('.') || name.startsWith('__pulsestorage')) continue;
      final newDest = p.join(destPath, name);
      if (entity is Directory) {
        await _copyDirectoryRecursive(entity, newDest, onFile: onFile);
      } else if (entity is File) {
        await entity.copy(newDest);
        try {
          final mtime = await entity.lastModified();
          await File(newDest).setLastModified(mtime);
        } catch (_) {}
        onFile();
      }
    }
  }

  /// Menu contextuel sur un élément d'un panneau — propose de le
  /// transférer vers l'autre panneau, quelle que soit la combinaison
  /// Box/Local des deux côtés. La destination utilise le dossier
  /// COURANT (chemin partagé) déjà résolu pour l'autre panneau.
  void _showPaneItemMenu(int index, TreeNode node) {
    final pane  = _panes[index];
    final other = _panes[1 - index];
    final otherLabel = index == 0 ? 'droit' : 'gauche';

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 40, height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Text(node.item.iconEmoji, style: const TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    node.item.name,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const Divider(height: 20),
            if (other.notFound && !other.isBox)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  '⚠️ Le dossier de destination sera créé automatiquement.',
                  style: TextStyle(fontSize: 11, color: Colors.orange),
                ),
              ),
            if (other.notFound && other.isBox)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  '❌ Ce sous-dossier n\'existe pas sur Box de l\'autre côté — impossible d\'uploader ici.',
                  style: TextStyle(fontSize: 11, color: Colors.red),
                ),
              )
            else
              ListTile(
                dense:   true,
                leading: const Icon(Icons.compare_arrows, color: Color(0xFF0061D5)),
                title:   Text(
                  node.isFolder
                      ? 'Copier vers le panneau $otherLabel (récursif)'
                      : 'Copier vers le panneau $otherLabel',
                ),
                onTap: () async {
                  Navigator.pop(context);
                  String msg;
                  if (!pane.isBox && !other.isBox) {
                    msg = await _copyLocalToLocal(
                      node.localPath!, other.resolvedLocalPath ?? other.rootPath,
                    );
                  } else if (!pane.isBox && other.isBox) {
                    msg = await ref.read(treeProvider.notifier).transferBetweenPanes(
                      node,
                      destLocalFolder: '',
                      destBoxFolderId: other.resolvedBoxFolderId!,
                    );
                  } else if (pane.isBox && !other.isBox) {
                    msg = await ref.read(treeProvider.notifier).transferBetweenPanes(
                      node,
                      destLocalFolder: other.resolvedLocalPath ?? other.rootPath,
                      destBoxFolderId: '',
                    );
                  } else {
                    msg = '⚠️ Box → Box non pris en charge ici (utilisez le transfert cross-compte).';
                  }
                  if (!mounted) return;
                  ref.read(treeProvider.notifier).setStatus(
                    msg, isError: msg.startsWith('❌') || msg.startsWith('⚠️'),
                  );
                  await _loadBothPanes();
                },
              ),
            if (!node.isFolder)
              ListTile(
                dense:   true,
                leading: const Icon(Icons.visibility, color: Colors.grey),
                title: const Text('Prévisualiser'),
                onTap: () {
                  Navigator.pop(context);
                  _previewItem(node);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Affiche un aperçu de l'élément absent de ce côté (emprunté à
  /// l'autre panneau) et permet de mémoriser une action de transfert
  /// vers ce côté, sans l'exécuter immédiatement.
  /// Détermine les actions disponibles pour une ligne fusionnée,
  /// dans l'ordre du cycle (le premier est toujours "aucune action") :
  ///  - transfert (flèche) si un côté est absent
  ///  - suppression si un côté Box existe pour cette ligne
  List<_RowActionKind> _availableActionsFor(_PairedRow row) {
    final list = <_RowActionKind>[_RowActionKind.none];
    if (row.left == null || row.right == null) {
      list.add(_RowActionKind.transfer);
    }
    final hasBoxNode =
        (_panes[0].isBox && row.left  != null) ||
        (_panes[1].isBox && row.right != null);
    if (hasBoxNode) list.add(_RowActionKind.delete);
    return list;
  }

  /// Icône affichée dans la colonne centrale pour une ligne, selon
  /// l'action actuellement sélectionnée (ou l'action par défaut
  /// "ne rien faire").
  String _rowActionIcon(_PairedRow row, _RowActionKind kind) {
    switch (kind) {
      case _RowActionKind.none:
        return '—';
      case _RowActionKind.delete:
        return '🗑️';
      case _RowActionKind.transfer:
        // Flèche pointant vers le côté ABSENT (destination du transfert)
        return row.left == null ? '⬅️' : '➡️';
    }
  }

  /// Fait avancer l'action sélectionnée pour cette ligne au suivant
  /// dans le cycle circulaire (retour à "aucune" après la dernière).
  void _cycleRowAction(_PairedRow row) {
    final available = _availableActionsFor(row);
    if (available.length <= 1) return; // rien à cycler
    final current = _rowActions[row.name] ?? _RowActionKind.none;
    final idx  = available.indexOf(current);
    final next = available[(idx + 1) % available.length];
    setState(() {
      if (next == _RowActionKind.none) {
        _rowActions.remove(row.name);
      } else {
        _rowActions[row.name] = next;
      }
    });
    _persistDualActions();
  }

  void _resetRowActions() {
    setState(_rowActions.clear);
    _persistDualActions();
  }

  /// Exécute toutes les actions sélectionnées, en séquence.
  Future<void> _executeRowActions() async {
    final entries = Map<String, _RowActionKind>.from(_rowActions);
    if (entries.isEmpty) return;
    final rows  = _mergedRows; // capturer l'état courant avant tout rechargement
    final total = entries.length;
    var   done  = 0;

    for (final entry in entries.entries) {
      _PairedRow? row;
      for (final r in rows) {
        if (r.name == entry.key) { row = r; break; }
      }
      if (row == null) { done++; continue; }

      final actionLabel = entry.value == _RowActionKind.delete
          ? 'Suppression'
          : 'Transfert';
      setState(() {
        _rowActionProgress = _RowActionProgress(
          currentName: entry.key,
          actionLabel: actionLabel,
          done:        done,
          total:       total,
        );
      });

      String msg;
      if (entry.value == _RowActionKind.delete) {
        TreeNode? boxNode;
        String? parentFolderId;
        if (_panes[0].isBox && row.left != null) {
          boxNode = row.left;
          parentFolderId = _panes[0].resolvedBoxFolderId;
        } else if (_panes[1].isBox && row.right != null) {
          boxNode = row.right;
          parentFolderId = _panes[1].resolvedBoxFolderId;
        }
        if (boxNode == null || parentFolderId == null) {
          msg = '❌ ${entry.key} : élément Box introuvable pour la suppression.';
        } else {
          msg = await ref.read(treeProvider.notifier).deleteBoxItemStandalone(
            boxNode, parentFolderId: parentFolderId,
          );
        }
      } else if (entry.value == _RowActionKind.transfer) {
        final missingLeft = row.left == null;
        final srcIndex  = missingLeft ? 1 : 0;
        final destIndex = 1 - srcIndex;
        final srcNode   = missingLeft ? row.right! : row.left!;
        final srcPane   = _panes[srcIndex];
        final destPane  = _panes[destIndex];

        if (!srcPane.isBox && !destPane.isBox) {
          msg = await _copyLocalToLocal(
            srcNode.localPath!, destPane.resolvedLocalPath ?? destPane.rootPath,
          );
        } else if (!srcPane.isBox && destPane.isBox) {
          if (destPane.resolvedBoxFolderId == null) {
            msg = '❌ ${entry.key} : dossier Box de destination introuvable.';
          } else {
            msg = await ref.read(treeProvider.notifier).transferBetweenPanes(
              srcNode,
              destLocalFolder: '',
              destBoxFolderId: destPane.resolvedBoxFolderId!,
            );
          }
        } else if (srcPane.isBox && !destPane.isBox) {
          msg = await ref.read(treeProvider.notifier).transferBetweenPanes(
            srcNode,
            destLocalFolder: destPane.resolvedLocalPath ?? destPane.rootPath,
            destBoxFolderId: '',
          );
        } else {
          msg = '⚠️ ${entry.key} : Box → Box non pris en charge ici.';
        }
      } else {
        done++;
        continue;
      }

      done++;
      if (mounted) {
        ref.read(treeProvider.notifier).setStatus(
          msg, isError: msg.startsWith('❌') || msg.startsWith('⚠️'),
        );
        setState(() {
          _rowActionProgress = _RowActionProgress(
            currentName: entry.key,
            actionLabel: actionLabel,
            done:        done,
            total:       total,
          );
        });
      }
    }

    if (mounted) {
      setState(() {
        _rowActions.clear();
        _rowActionProgress = null;
      });
    }
    await _persistDualActions(); // vider la persistance (dossier terminé)
    await _loadBothPanes();
  }

  /// Gère les flèches haut/bas et Page Up/Down pour faire défiler
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // Garde-fou : n'agir QUE si la liste a réellement le focus actif.
    // Si le focus est ailleurs (ex: champ de recherche), laisser
    // l'événement filer vers son destinataire réel sans y toucher.
    if (!node.hasFocus) return KeyEventResult.ignored;

    double? delta;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        delta = _rowHeight;
        break;
      case LogicalKeyboardKey.arrowUp:
        delta = -_rowHeight;
        break;
      case LogicalKeyboardKey.pageDown:
        delta = _rowHeight * 10;
        break;
      case LogicalKeyboardKey.pageUp:
        delta = -_rowHeight * 10;
        break;
      case LogicalKeyboardKey.home:
        _scrollController.jumpTo(0);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.end:
        _scrollController.jumpTo(
          _scrollController.position.maxScrollExtent,
        );
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }

    if (delta != null && _scrollController.hasClients) {
      final target = (_scrollController.offset + delta).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 120),
        curve:    Curves.easeOut,
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ── Rendu de la vue double panneau ─────────────────────────

  /// Fusionne les deux panneaux en une liste UNIQUE alignée par nom.
  /// Un nom présent d'un seul côté produit une ligne avec une cellule
  /// grisée de l'autre côté (élément absent).
  List<_PairedRow> get _mergedRows {
    final itemsA = _panes[0].items;
    final itemsB = _panes[1].items;
    final names  = <String>{};
    for (final n in itemsA) names.add(n.item.name);
    for (final n in itemsB) names.add(n.item.name);

    final rows = names.map((name) {
      return _PairedRow(
        name:  name,
        left:  _findChildByName(itemsA, name),
        right: _findChildByName(itemsB, name),
      );
    }).toList();

    rows.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return rows;
  }

  Widget _buildDualPaneView() {
    final loading   = _panes[0].loading || _panes[1].loading;
    final allRows   = _mergedRows;
    final rows      = _onlyMissing
        ? allRows.where((r) => r.left == null || r.right == null).toList()
        : allRows;
    final missingCount = allRows.where((r) => r.left == null || r.right == null).length;

    return Column(
      children: [
        // Fil d'ariane PARTAGÉ + filtre "manquants uniquement"
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          color: const Color(0xFFF0F4FF),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 2,
                  children: [
                    GestureDetector(
                      onTap: () => _sharedNavigateToBreadcrumb(0),
                      child: Text(
                        '🏠 Racine',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: _sharedPath.isEmpty ? FontWeight.w600 : FontWeight.normal,
                          color: const Color(0xFF0061D5),
                        ),
                      ),
                    ),
                    for (var i = 0; i < _sharedPath.length; i++)
                      GestureDetector(
                        onTap: () => _sharedNavigateToBreadcrumb(i + 1),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(' / ', style: TextStyle(fontSize: 11, color: Colors.grey)),
                            Text(
                              _sharedPath[i],
                              style: TextStyle(
                                fontSize: 11,
                                color: const Color(0xFF1E3A5F),
                                fontWeight: i == _sharedPath.length - 1
                                    ? FontWeight.w600 : FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              // Filtre : n'afficher que les éléments manquants
              GestureDetector(
                onTap: () => setState(() => _onlyMissing = !_onlyMissing),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _onlyMissing ? const Color(0xFF0061D5) : Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _onlyMissing ? const Color(0xFF0061D5) : const Color(0xFFE0E6F0),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.filter_alt,
                        size: 13,
                        color: _onlyMissing ? Colors.white : const Color(0xFF1E3A5F),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        missingCount > 0 ? 'Manquants ($missingCount)' : 'Manquants',
                        style: TextStyle(
                          fontSize:   10,
                          fontWeight: FontWeight.w600,
                          color: _onlyMissing ? Colors.white : const Color(0xFF1E3A5F),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        // Sélecteurs de source — un par panneau, côte à côte
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          color: const Color(0xFFF7F9FF),
          child: Row(
            children: [
              Expanded(child: _buildSourceSelector(0)),
              Container(width: 1, height: 20, color: const Color(0xFFE0E6F0)),
              Expanded(child: _buildSourceSelector(1)),
            ],
          ),
        ),
        // En-tête colonnes
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xFFE8EDF8))),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _panes[0].notFound ? '◀ (introuvable ici)' : '◀ GAUCHE',
                  style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.bold,
                    color: _panes[0].notFound ? Colors.grey : const Color(0xFF0061D5),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  _panes[1].notFound ? '(introuvable ici) ▶' : 'DROITE ▶',
                  style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.bold,
                    color: _panes[1].notFound ? Colors.grey : const Color(0xFF0061D5),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Liste UNIQUE fusionnée — un seul ListView → défilement
        // automatiquement synchronisé entre les deux colonnes.
        Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : rows.isEmpty
                  ? Center(
                      child: Text(
                        _onlyMissing ? 'Aucun élément manquant' : 'Dossier vide',
                        style: const TextStyle(color: Colors.grey, fontSize: 12),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: rows.length,
                      itemBuilder: (_, i) => _buildPairedRow(rows[i]),
                    ),
        ),
        // Barre d'actions : actions sélectionnées en attente d'exécution
        // Barre de progression pendant l'exécution des actions
        if (_rowActionProgress != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: const Color(0xFFEFF6FF),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value:           _rowActionProgress!.fraction,
                    backgroundColor: const Color(0xFFBFDBFE),
                    valueColor:      const AlwaysStoppedAnimation<Color>(Color(0xFF0061D5)),
                    minHeight: 5,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _rowActionProgress!.label,
                  style: const TextStyle(fontSize: 11, color: Color(0xFF1E40AF)),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        if (_rowActions.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.06),
                  blurRadius: 8,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _rowActionProgress == null ? _resetRowActions : null,
                    icon:  const Icon(Icons.clear_all, size: 18),
                    label: const Text('Réinitialiser'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                      side: const BorderSide(color: Colors.red),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    onPressed: _rowActionProgress == null ? _executeRowActions : null,
                    icon:  const Icon(Icons.play_arrow, size: 20),
                    label: Text(
                      _rowActionProgress == null
                          ? 'Exécuter (${_rowActions.length})'
                          : 'En cours…',
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0061D5),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildSourceSelector(int index) {
    final pane = _panes[index];
    return Wrap(
      spacing: 4,
      children: [
        _SourceChip(
          label:    '☁️ Box',
          selected: pane.isBox,
          onTap:    () => _setPaneSource(index, isBox: true),
        ),
        if (widget.localFolder.isNotEmpty)
          _SourceChip(
            label:    '💾 D1',
            selected: !pane.isBox && pane.rootPath == widget.localFolder,
            onTap: () => _setPaneSource(
              index, isBox: false, localRoot: widget.localFolder,
            ),
          ),
        if (widget.localFolder2.isNotEmpty)
          _SourceChip(
            label:    '💾 D2',
            selected: !pane.isBox && pane.rootPath == widget.localFolder2,
            onTap: () => _setPaneSource(
              index, isBox: false, localRoot: widget.localFolder2,
            ),
          ),
        _SourceChip(
          label:    '📂…',
          selected: false,
          onTap:    () => _pickCustomFolder(index),
        ),
        if (!pane.isBox)
          _SourceChip(
            label:    pane.linkedBoxRootId == '0' ? '🔗' : '🔗✓',
            selected: false,
            onTap: () => _promptLinkBoxFolder(
              index,
              isSecondSlot: pane.rootPath == widget.localFolder2,
            ),
          ),
      ],
    );
  }

  Widget _buildPairedRow(_PairedRow row) {
    final selectedAction = _rowActions[row.name] ?? _RowActionKind.none;
    final available      = _availableActionsFor(row);
    final canCycle       = available.length > 1;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _PaneCell(
              node:      row.left,
              reference: row.left ?? row.right,
              onTap: () {
                final n = row.left;
                if (n == null) return;
                if (n.isFolder) {
                  _sharedNavigateInto(n);
                } else {
                  _previewItem(n);
                }
              },
              onLongPress: row.left == null
                  ? null
                  : () => _showPaneItemMenu(0, row.left!),
            ),
          ),
          // ── Colonne d'actions centrale ────────────────────
          GestureDetector(
            onTap: canCycle ? () => _cycleRowAction(row) : null,
            child: Container(
              width: 36,
              color: selectedAction != _RowActionKind.none
                  ? const Color(0xFF0061D5).withOpacity(0.08)
                  : Colors.transparent,
              alignment: Alignment.center,
              child: Text(
                _rowActionIcon(row, selectedAction),
                style: TextStyle(
                  fontSize: selectedAction == _RowActionKind.none ? 14 : 16,
                  color: selectedAction == _RowActionKind.none
                      ? Colors.grey[350]
                      : null,
                ),
              ),
            ),
          ),
          Expanded(
            child: _PaneCell(
              node:      row.right,
              reference: row.left ?? row.right,
              onTap: () {
                final n = row.right;
                if (n == null) return;
                if (n.isFolder) {
                  _sharedNavigateInto(n);
                } else {
                  _previewItem(n);
                }
              },
              onLongPress: row.right == null
                  ? null
                  : () => _showPaneItemMenu(1, row.right!),
            ),
          ),
        ],
      ),
    );
  }

  // ── Retour arrière ────────────────────────────────────────
  // ── Retour arrière ────────────────────────────────────────
  // ── Retour arrière ────────────────────────────────────────

  Future<bool> _onBack() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text(
          'Revenir à l\'écran de connexion et se déconnecter de Box ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Déconnecter',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(authNotifierProvider.notifier).logout();
      ref.read(treeProvider.notifier).reset();
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
    }
    return false;
  }

  /// Session Box expirée : déconnecte proprement et revient à l'écran
  /// de connexion, avec un message explicatif.
  Future<void> _handleSessionExpired() async {
    if (!mounted) return;

    // Afficher l'explication AVANT de naviguer (context encore valide)
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('🔒 Session expirée'),
        content: const Text(
          'Votre session Box a expiré ou a été révoquée.\n'
          'Veuillez vous reconnecter.',
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );

    await ref.read(authNotifierProvider.notifier).logout();
    ref.read(treeProvider.notifier).reset();
    if (!mounted) return;

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
  }

  // ── Menu contextuel ───────────────────────────────────────

  void _showContextMenu(TreeNode node) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _ContextMenu(
        node:   node,
        onAction: (action) {
          Navigator.pop(context);
          _handleDirectAction(node, action);
        },
      ),
    );
  }

  Future<void> _handleDirectAction(TreeNode node, ItemAction action) async {
    final notifier = ref.read(treeProvider.notifier);
    switch (action) {
      case ItemAction.download:
        await notifier.downloadItem(node.item.id);
        break;
      case ItemAction.deleteBox:
        final ok = await _confirmDelete(node.item.name);
        if (ok) await notifier.deleteItem(node.item.id);
        break;
      case ItemAction.rename:
        final newName = await _promptRename(node.item.name);
        if (newName != null) await notifier.renameItem(node.item.id, newName);
        break;
      case ItemAction.compare:
        await notifier.downloadItem(node.item.id);
        break;
      case ItemAction.open:
        await _previewItem(node);
        break;
      default:
        break;
    }
  }

  /// Télécharge (si besoin) et ouvre un fichier avec la visionneuse
  /// système (PDF, image, vidéo, etc. — selon les apps installées).
  /// Pour un fichier présent uniquement en local, l'ouvre directement
  /// sans passer par Box.
  Future<void> _previewItem(TreeNode node) async {
    if (node.isFolder) return;

    final notifier = ref.read(treeProvider.notifier);
    String? path;
    if (node.isLocalOnly) {
      path = node.localPath;
      if (path == null || !File(path).existsSync()) {
        notifier.setStatus(
          '❌ Fichier local introuvable',
          isError: true,
        );
        return;
      }
    } else {
      path = await notifier.previewItem(node.item.id);
      if (path == null) return; // erreur déjà affichée dans le statut
    }

    final result = await OpenFilex.open(path);
    if (result.type != ResultType.done && mounted) {
      notifier.setStatus(
        '❌ Impossible d\'ouvrir : ${result.message}',
        isError: true,
      );
    }
  }

  Future<bool> _confirmDelete(String name) async {
    return await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Supprimer'),
        content: Text('Supprimer « $name » sur Box ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Supprimer',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    ) ?? false;
  }

  Future<String?> _promptRename(String current) async {
    final ctrl = TextEditingController(text: current);
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Renommer'),
        content: TextField(
          controller: ctrl,
          autofocus:  true,
          decoration: const InputDecoration(labelText: 'Nouveau nom'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, ctrl.text.trim()),
            child: const Text('Renommer'),
          ),
        ],
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final tree      = ref.watch(treeProvider);
    final hasActs   = tree.hasActions;

    // Session Box expirée (refresh token révoqué) → reconnexion requise
    ref.listen<TreeState>(treeProvider, (previous, next) {
      if (next.sessionExpired && !(previous?.sessionExpired ?? false)) {
        _handleSessionExpired();
      }
    });

    // Donner le focus clavier UNE SEULE FOIS au tout premier affichage
    // (flèches haut/bas actives sans clic préalable). Ne JAMAIS le
    // redemander ensuite — sinon ça arracherait le focus au champ de
    // recherche à chaque frappe.
    if (!_hasRequestedInitialFocus) {
      _hasRequestedInitialFocus = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _keyboardFocus.requestFocus();
      });
    }

    return PopScope(
      canPop: false,
      onPopInvoked: (_) => _onBack(),
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F7FF),
        body: SafeArea(
          child: Column(
            children: [
              // ── Header ───────────────────────────────────
              _Header(
                connectionName: widget.connectionName,
                cacheStatus:    tree.cacheInfo,
                onLogout:       _onBack,
                onExpandAll:    () => ref.read(treeProvider.notifier).expandAll(),
                onCollapseAll:  () => ref.read(treeProvider.notifier).collapseAll(),
                onCompareAll:   tree.localFolder.isNotEmpty
                    ? () => ref.read(treeProvider.notifier).recomputeAllSyncStatus()
                    : null,
                onToggleDualPane: _toggleDualPane,
                isDualPane:       _dualPane,
              ),

              // ── Barre de progression indexation ──────────
              if (tree.isIndexing && tree.indexing != null)
                _IndexingBar(progress: tree.indexing!),

              // ── Barre de progression téléchargement/upload ──
              if (tree.isTransferring && tree.transfer != null)
                _TransferBar(progress: tree.transfer!),

              // ── Panneau stats de synchronisation ─────────
              if (tree.localFolder.isNotEmpty &&
                  tree.syncStats.total > 0)
                _SyncStatsPanel(
                  stats:      tree.syncStats,
                  hasFolder:  tree.localFolder.isNotEmpty,
                ),

              // ── Statut ───────────────────────────────────
              if (tree.statusMessage != null)
                _StatusBanner(
                  message: tree.statusMessage!,
                  isError: tree.statusIsError,
                  onDismiss: () =>
                      ref.read(treeProvider.notifier).clearStatus(),
                ),

              // ── Barre de recherche ─────────────────────────
              if (!tree.isLoading &&
                  (tree.flatNodes.isNotEmpty || tree.isSearching))
                _SearchBar(
                  key:          const ValueKey('explorer_search_bar'),
                  initialQuery: tree.searchQuery,
                  onChanged: (q) =>
                      ref.read(treeProvider.notifier).setSearch(q),
                  onClear: () =>
                      ref.read(treeProvider.notifier).clearSearch(),
                  resultCount: tree.isSearching ? tree.flatNodes.length : null,
                ),

              // ── En-tête de colonnes (style explorateur) ───
              if (!tree.isLoading && tree.flatNodes.isNotEmpty)
                const _ColumnHeader(),

              // ── Liste arborescente OU vue double panneau ──
              Expanded(
                child: _dualPane
                    ? _buildDualPaneView()
                    : (tree.isLoading
                        ? const Center(child: CircularProgressIndicator())
                        : tree.flatNodes.isEmpty
                            ? const Center(
                                child: Text(
                                  'Dossier vide',
                                  style: TextStyle(color: Colors.grey),
                                ),
                              )
                            : Focus(
                                focusNode: _keyboardFocus,
                                onKeyEvent: _handleKey,
                                child: ListView.builder(
                                  controller: _scrollController,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  itemCount: tree.flatNodes.length,
                                  itemBuilder: (_, i) {
                                    final node = tree.flatNodes[i];
                                    return _TreeRow(
                                      node:        node,
                                      rowIndex:    i,
                                      onToggle:    () => ref
                                          .read(treeProvider.notifier)
                                          .toggleFolder(node.item.id),
                                      onCycleAction: () => ref
                                          .read(treeProvider.notifier)
                                          .cycleAction(node.item.id),
                                      onResetAction: () => ref
                                          .read(treeProvider.notifier)
                                          .resetAction(node.item.id),
                                      onPreview:     () => _previewItem(node),
                                      onLongPress:   () => _showContextMenu(node),
                                    );
                                  },
                                ),
                              )),
              ),

              // ── Barre d'actions en bas (masquée en vue double) ──
              if (!_dualPane)
                _ActionBar(
                  hasActions: hasActs,
                  onExecute:  () =>
                      ref.read(treeProvider.notifier).executeActions(),
                  onReset: hasActs
                      ? () => ref.read(treeProvider.notifier).resetAllActions()
                      : null,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════
// WIDGETS INTERNES
// ══════════════════════════════════════════════════════════

// ── Header ────────────────────────────────────────────────

class _Header extends StatelessWidget {
  final String       connectionName;
  final String       cacheStatus;
  final Future<void> Function() onLogout;
  final VoidCallback onExpandAll;
  final VoidCallback onCollapseAll;
  final VoidCallback? onCompareAll;
  final VoidCallback  onToggleDualPane;
  final bool          isDualPane;

  const _Header({
    required this.connectionName,
    required this.cacheStatus,
    required this.onLogout,
    required this.onExpandAll,
    required this.onCollapseAll,
    required this.onToggleDualPane,
    required this.isDualPane,
    this.onCompareAll,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: const BoxDecoration(
        color: Color(0xFF0061D5),
        borderRadius: BorderRadius.only(
          bottomLeft:  Radius.circular(16),
          bottomRight: Radius.circular(16),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('📦', style: TextStyle(fontSize: 20)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  connectionName,
                  style: const TextStyle(
                    color:      Colors.white,
                    fontSize:   15,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // Vue double panneau
              IconButton(
                onPressed: onToggleDualPane,
                icon: Icon(
                  isDualPane ? Icons.view_agenda : Icons.view_column,
                  color: Colors.white,
                  size: 22,
                ),
                tooltip: isDualPane
                    ? 'Revenir à la vue simple'
                    : 'Vue double panneau (comparer/transférer)',
                padding: const EdgeInsets.all(4),
              ),
              // Comparer tout (Box ↔ disque)
              if (onCompareAll != null)
                IconButton(
                  onPressed: onCompareAll,
                  icon:    const Icon(Icons.compare_arrows,
                      color: Colors.white, size: 22),
                  tooltip: 'Comparer Box ↔ disque local',
                  padding: const EdgeInsets.all(4),
                ),
              // Expand / Collapse
              IconButton(
                onPressed: onExpandAll,
                icon:    const Icon(Icons.unfold_more,
                    color: Colors.white, size: 22),
                tooltip: 'Tout développer',
                padding: const EdgeInsets.all(4),
              ),
              IconButton(
                onPressed: onCollapseAll,
                icon:    const Icon(Icons.unfold_less,
                    color: Colors.white, size: 22),
                tooltip: 'Tout réduire',
                padding: const EdgeInsets.all(4),
              ),
              // Menu kebab
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, color: Colors.white),
                onSelected: (v) {
                  if (v == 'logout') onLogout();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'about',
                    child: Row(children: [
                      Icon(Icons.info_outline, size: 18),
                      SizedBox(width: 8),
                      Text('À propos de PulseStorage'),
                    ]),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'logout',
                    child: Row(children: [
                      Icon(Icons.logout, size: 18, color: Colors.red),
                      SizedBox(width: 8),
                      Text('Déconnecter',
                          style: TextStyle(color: Colors.red)),
                    ]),
                  ),
                ],
              ),
            ],
          ),
          if (cacheStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 2),
              child: Text(
                cacheStatus,
                style: TextStyle(
                  color:    Colors.white.withOpacity(0.75),
                  fontSize: 11,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── Barre de progression indexation ──────────────────────

class _IndexingBar extends StatelessWidget {
  final IndexingProgress progress;

  const _IndexingBar({required this.progress});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFEFF6FF),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Row(
        children: [
          const SizedBox(
            width: 14, height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF0061D5)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Barre de progression si on connaît le total
                if (progress.total > 0) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value:           progress.fraction,
                      backgroundColor: const Color(0xFFBFDBFE),
                      valueColor:      const AlwaysStoppedAnimation<Color>(
                        Color(0xFF0061D5),
                      ),
                      minHeight: 4,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                // Titre de la phase en cours (gras)
                Text(
                  '${progress.phase.icon} ${progress.phase.label}',
                  style: const TextStyle(
                    fontSize:   11,
                    fontWeight: FontWeight.bold,
                    color:      Color(0xFF1E40AF),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                // Détail : fichier/dossier en cours de traitement
                if (progress.currentFile.isNotEmpty)
                  Text(
                    progress.currentFile,
                    style: TextStyle(
                      fontSize: 10,
                      color:    const Color(0xFF1E40AF).withOpacity(0.75),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          if (progress.total > 0)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                '${(progress.fraction * 100).toStringAsFixed(0)}%',
                style: const TextStyle(
                  fontSize:   11,
                  fontWeight: FontWeight.bold,
                  color:      Color(0xFF0061D5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── Barre de progression téléchargement / upload ──────────

class _TransferBar extends StatelessWidget {
  final TransferProgress progress;

  const _TransferBar({required this.progress});

  @override
  Widget build(BuildContext context) {
    final color = progress.isUpload
        ? const Color(0xFF2E7D32)
        : const Color(0xFF0061D5);
    final bgColor = progress.isUpload
        ? const Color(0xFFE8F5E9)
        : const Color(0xFFEFF6FF);

    return Container(
      color: bgColor,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Row(
        children: [
          Icon(
            progress.isUpload ? Icons.upload : Icons.download,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (progress.bytesTotal > 0) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value:           progress.fraction,
                      backgroundColor: color.withOpacity(0.2),
                      valueColor:      AlwaysStoppedAnimation<Color>(color),
                      minHeight: 5,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Text(
                  progress.label,
                  style: TextStyle(fontSize: 11, color: color),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (progress.bytesTotal > 0)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                '${(progress.fraction * 100).toStringAsFixed(0)}%',
                style: TextStyle(
                  fontSize:   11,
                  fontWeight: FontWeight.bold,
                  color:      color,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── Bannière statut ────────────────────────────────────────

class _StatusBanner extends StatelessWidget {
  final String       message;
  final bool         isError;
  final VoidCallback onDismiss;

  const _StatusBanner({
    required this.message,
    required this.isError,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: isError ? const Color(0xFFFFEBEB) : const Color(0xFFE8F5E9),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                color:    isError
                    ? const Color(0xFFB71C1C)
                    : const Color(0xFF1B5E20),
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          GestureDetector(
            onTap:  onDismiss,
            child: Icon(Icons.close, size: 16,
                color: isError ? Colors.red : Colors.green),
          ),
        ],
      ),
    );
  }
}

// ── Ligne de l'arborescence ────────────────────────────────

// ── Barre de recherche ────────────────────────────────────

class _SearchBar extends StatefulWidget {
  final String         initialQuery;
  final void Function(String) onChanged;
  final VoidCallback   onClear;
  final int?           resultCount;

  const _SearchBar({
    super.key,
    required this.initialQuery,
    required this.onChanged,
    required this.onClear,
    this.resultCount,
  });

  @override
  State<_SearchBar> createState() => _SearchBarState();
}

class _SearchBarState extends State<_SearchBar> {
  late final TextEditingController _ctrl;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialQuery);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasQuery = _ctrl.text.isNotEmpty;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
      color: Colors.white,
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 34,
              child: TextField(
                controller:    _ctrl,
                focusNode:     _focusNode,
                autofocus:     false,
                textAlignVertical: TextAlignVertical.center,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText:       'Rechercher… (* = tous, doc* = doc…)',
                  hintStyle:      TextStyle(
                    fontSize: 12,
                    color:    Colors.grey[400],
                  ),
                  prefixIcon:     const Icon(
                    Icons.search,
                    size: 18,
                    color: Color(0xFF0061D5),
                  ),
                  suffixIcon: hasQuery
                      ? GestureDetector(
                          onTap: () {
                            _ctrl.clear();
                            widget.onClear();
                            setState(() {});
                          },
                          child: const Icon(
                            Icons.close,
                            size: 16,
                            color: Colors.grey,
                          ),
                        )
                      : null,
                  filled:         true,
                  fillColor:      const Color(0xFFF5F7FF),
                  contentPadding: EdgeInsets.zero,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(
                      color: Color(0xFFE0E6F0),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(
                      color: Color(0xFF0061D5),
                      width: 1.5,
                    ),
                  ),
                ),
                onTap: () => _focusNode.requestFocus(),
                onChanged: (v) {
                  widget.onChanged(v);
                  setState(() {});
                },
              ),
            ),
          ),
          // Compteur de résultats
          if (widget.resultCount != null)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8, vertical: 3,
                ),
                decoration: BoxDecoration(
                  color:        const Color(0xFF0061D5).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${widget.resultCount}',
                  style: const TextStyle(
                    fontSize:   12,
                    fontWeight: FontWeight.w600,
                    color:      Color(0xFF0061D5),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── En-tête de colonnes (Nom / Taille / Modifié) ──────────

class _ColumnHeader extends StatelessWidget {
  const _ColumnHeader();

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize:   10,
      fontWeight: FontWeight.w600,
      color:      Colors.grey[500],
      letterSpacing: 0.3,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 6, 12, 4),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFFE8EDF8))),
      ),
      child: Row(
        children: [
          Expanded(flex: 5, child: Text('NOM', style: style)),
          SizedBox(
            width: 56,
            child: Text('TAILLE', style: style, textAlign: TextAlign.right),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: SizedBox(
              width: 96,
              child: Text('MODIFIÉ', style: style, textAlign: TextAlign.right),
            ),
          ),
          const SizedBox(width: 24), // espace pour la puce d'action
        ],
      ),
    );
  }
}

class _TreeRow extends StatelessWidget {
  final TreeNode     node;
  final int          rowIndex;
  final VoidCallback onToggle;
  final VoidCallback onCycleAction;
  final VoidCallback onResetAction;
  final VoidCallback onPreview;
  final VoidCallback onLongPress;

  const _TreeRow({
    required this.node,
    required this.rowIndex,
    required this.onToggle,
    required this.onCycleAction,
    required this.onResetAction,
    required this.onPreview,
    required this.onLongPress,
  });

  // Icône principale de l'item
  Widget _buildLeadingIcon() {
    final action = node.selectedAction;

    if (node.actionRunning) {
      return const SizedBox(
        width: 36, height: 36,
        child: Center(
          child: SizedBox(
            width: 20, height: 20,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      );
    }

    if (action != ItemAction.none) {
      return GestureDetector(
        onTap:        onCycleAction,
        onDoubleTap:  onResetAction,
        child: SizedBox(
          width: 36, height: 36,
          child: Center(
            child: Text(
              action.emoji,
              style: const TextStyle(fontSize: 22),
            ),
          ),
        ),
      );
    }

    // ── Dossier : pastille neutre + badge récapitulatif ──────
    if (node.isFolder) {
      final emoji = node.loading ? '⏳' :
                    node.isLocalOnly ? '💾' :
                    node.expanded ? '📂' : '📁';
      final summary = node.folderSyncSummary();

      return GestureDetector(
        onTap:       onCycleAction,
        onDoubleTap: onResetAction,
        child: SizedBox(
          width: 40, height: 40,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Center(
                child: Text(emoji, style: const TextStyle(fontSize: 24)),
              ),
              if (!summary.isEmpty && !node.isLocalOnly)
                Positioned(
                  right: -2, top: -2,
                  child: _FolderBadge(summary: summary),
                ),
            ],
          ),
        ),
      );
    }

    // ── Fichier : icône directe, pastille colorée si statut connu ──
    final status    = node.syncStatus;
    final hasStatus = status != SyncStatus.unknown;

    return GestureDetector(
      onTap:       onCycleAction,
      onDoubleTap: onResetAction,
      child: SizedBox(
        width: 36, height: 36,
        child: hasStatus
            // Avec statut : fond coloré + bordure fine
            ? Container(
                decoration: BoxDecoration(
                  color:  status.backgroundColor,
                  shape:  BoxShape.circle,
                  border: Border.all(
                    color: status.accentColor.withOpacity(0.5),
                    width: 1.4,
                  ),
                ),
                child: Center(
                  child: Text(
                    node.item.iconEmoji,
                    style: const TextStyle(fontSize: 19),
                  ),
                ),
              )
            // Sans statut : juste l'emoji, sans aucun cercle
            : Center(
                child: Text(
                  node.item.iconEmoji,
                  style: const TextStyle(fontSize: 22),
                ),
              ),
      ),
    );
  }

  // Préfixe +/- pour les dossiers
  String get _folderPrefix {
    if (!node.isFolder) return '';
    if (node.children.isEmpty && !node.expanded) return '+ ';
    return node.expanded ? '− ' : '+ ';
  }

  String _formatSize(int bytes) {
    if (bytes <= 0)             return '';
    if (bytes < 1024)           return '$bytes o';
    if (bytes < 1024 * 1024)   return '${(bytes / 1024).toStringAsFixed(0)} Ko';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} Mo';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} Go';
  }

  @override
  Widget build(BuildContext context) {
    const indentUnit = 18.0;
    final isFolder = node.isFolder;
    final name     = node.item.name;

    // Date formatée (fichiers uniquement) — format français
    String? dateStr;
    if (!isFolder && node.item.modifiedAt != null) {
      try {
        final dt = DateTime.parse(node.item.modifiedAt!).toLocal();
        dateStr =
            '${dt.day.toString().padLeft(2,'0')}/'
            '${dt.month.toString().padLeft(2,'0')}/'
            '${dt.year} '
            '${dt.hour.toString().padLeft(2,'0')}:'
            '${dt.minute.toString().padLeft(2,'0')}';
      } catch (_) {}
    }

    final sizeStr = !isFolder ? _formatSize(node.item.size) : '';

    return GestureDetector(
      onTap:        isFolder ? onToggle : onPreview,
      onLongPress:  onLongPress,
      onDoubleTap:  onResetAction,
      child: Container(
        color: rowIndex.isOdd
            ? const Color(0xFFFAFBFD)
            : Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // ── Lignes de guidage verticales (style explorateur) ──
            for (var d = 0; d < node.depth; d++)
              SizedBox(
                width: indentUnit,
                child: Center(
                  child: Container(
                    width: 1,
                    color: const Color(0xFFE0E6F0),
                  ),
                ),
              ),

            const SizedBox(width: 4),

            // Retrait supplémentaire pour les fichiers : les dossiers
            // ont le préfixe +/- qui les distingue déjà, les fichiers
            // gagnent un léger décalage pour bien se voir comme du
            // contenu plutôt que des éléments de navigation.
            if (!isFolder) const SizedBox(width: 10),

            // Icône cliquable (cycle d'actions / statut)
            _buildLeadingIcon(),
            const SizedBox(width: 6),

            // ── Colonne nom (alignée à gauche, extensible) ──────
            Expanded(
              flex: 5,
              child: Row(
                children: [
                  if (isFolder)
                    Padding(
                      padding: const EdgeInsets.only(right: 2),
                      child: Text(
                        _folderPrefix,
                        style: const TextStyle(
                          fontSize:   13,
                          fontWeight: FontWeight.w700,
                          color:      Color(0xFF0061D5),
                        ),
                      ),
                    ),
                  Expanded(
                    child: Text(
                      name,
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        fontSize:   isFolder ? 13 : 12,
                        fontWeight: isFolder
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: node.isLocalOnly
                            ? const Color(0xFF6A1B9A) // violet = local-only
                            : (isFolder
                                ? const Color(0xFF1E3A5F)
                                : Colors.black87),
                        fontStyle: node.isLocalOnly
                            ? FontStyle.italic
                            : FontStyle.normal,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),

            // ── Colonne taille (largeur fixe, alignée à droite) ──
            if (!isFolder)
              SizedBox(
                width: 56,
                child: Text(
                  sizeStr,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                ),
              ),

            // ── Colonne date (largeur fixe, fichiers uniquement) ──
            if (!isFolder && dateStr != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: SizedBox(
                  width: 96,
                  child: Text(
                    dateStr,
                    textAlign: TextAlign.right,
                    style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                  ),
                ),
              ),

            // Action sélectionnée (petite puce)
            if (node.hasAction)
              Container(
                margin: const EdgeInsets.only(left: 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 6, vertical: 2,
                ),
                decoration: BoxDecoration(
                  color:        const Color(0xFF0061D5).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  node.selectedAction.emoji,
                  style: const TextStyle(fontSize: 14),
                ),
              ),

            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

// ── Menu contextuel ───────────────────────────────────────

class _ContextMenu extends StatelessWidget {
  final TreeNode                 node;
  final void Function(ItemAction) onAction;

  const _ContextMenu({required this.node, required this.onAction});

  @override
  Widget build(BuildContext context) {
    final actions = node.contextMenuActions();
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Poignée
          Center(
            child: Container(
              width: 40, height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          // Titre
          Row(
            children: [
              Text(
                node.isFolder ? '📁' : node.item.iconEmoji,
                style: const TextStyle(fontSize: 24),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      node.item.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize:   14,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (node.isFile && node.syncStatus != SyncStatus.unknown)
                      Text(
                        node.syncStatus.label,
                        style: TextStyle(
                          fontSize: 11,
                          color:    node.syncStatus.accentColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (node.isFolder) ...[
                      Builder(builder: (_) {
                        final summary = node.folderSyncSummary();
                        if (summary.isEmpty) {
                          return Text(
                            'Contenu non comparé',
                            style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                          );
                        }
                        final parts = <String>[
                          if (summary.synced    > 0) '${summary.synced} ✅',
                          if (summary.different > 0) '${summary.different} ⚠️',
                          if (summary.boxOnly   > 0) '${summary.boxOnly} ☁️',
                          if (summary.localOnly > 0) '${summary.localOnly} 💾',
                        ];
                        return Text(
                          parts.join('   '),
                          style: const TextStyle(fontSize: 11),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 20),
          // Actions
          ...actions.map((a) => ListTile(
            dense: true,
            leading: Text(a.emoji, style: const TextStyle(fontSize: 20)),
            title:   Text(a.label),
            onTap:   () => onAction(a),
          )),
        ],
      ),
    );
  }
}

// ── Barre d'actions bas ───────────────────────────────────

class _ActionBar extends StatelessWidget {
  final bool      hasActions;
  final Future<void> Function() onExecute;
  final VoidCallback? onReset;

  const _ActionBar({
    required this.hasActions,
    required this.onExecute,
    this.onReset,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color:  Colors.black.withOpacity(0.06),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        children: [
          // Bouton Reset (actif si actions sélectionnées)
          if (onReset != null)
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onReset,
                icon:      const Icon(Icons.clear_all, size: 18),
                label:     const Text('Réinitialiser'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red,
                  side: const BorderSide(color: Colors.red),
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 10,
                  ),
                ),
              ),
            ),
          if (onReset != null) const SizedBox(width: 8),

          // Bouton Exécuter
          Expanded(
            flex: 2,
            child: ElevatedButton.icon(
              onPressed: hasActions ? onExecute : null,
              icon:      const Icon(Icons.play_arrow, size: 20),
              label:     const Text('Exécuter'),
              style: ElevatedButton.styleFrom(
                backgroundColor: hasActions
                    ? const Color(0xFF0061D5)
                    : Colors.grey[300],
                foregroundColor: hasActions ? Colors.white : Colors.grey[500],
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12, vertical: 10,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════
// PANNEAU STATISTIQUES DE SYNCHRONISATION
// ══════════════════════════════════════════════════════════

class _SyncStatsPanel extends StatelessWidget {
  final SyncStats stats;
  final bool      hasFolder;

  const _SyncStatsPanel({required this.stats, required this.hasFolder});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE8EDF8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Ligne 1 : espace serveur + compteurs
          Row(
            children: [
              // Espace total Box
              _StatChip(
                emoji: '☁️',
                label: stats.totalSizeLabel,
                tooltip: 'Espace total sur Box',
                color: const Color(0xFFEFF6FF),
                textColor: const Color(0xFF0061D5),
              ),
              const SizedBox(width: 6),
              if (stats.synced > 0)
                _StatChip(
                  emoji: '✅',
                  label: '${stats.synced}',
                  tooltip: '${stats.synced} fichier(s) identique(s)',
                  color: const Color(0xFFE8F5E9),
                  textColor: const Color(0xFF1B5E20),
                ),
              if (stats.synced > 0) const SizedBox(width: 6),
              if (stats.different > 0)
                _StatChip(
                  emoji: '⚠️',
                  label: '${stats.different}',
                  tooltip: '${stats.different} fichier(s) différent(s)',
                  color: const Color(0xFFFFF8E1),
                  textColor: const Color(0xFF856404),
                ),
              if (stats.different > 0) const SizedBox(width: 6),
            ],
          ),
          if (stats.boxOnly > 0 || stats.localOnly > 0) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                if (stats.boxOnly > 0) ...[
                  _StatChip(
                    emoji: '☁️',
                    label: '${stats.boxOnly} absent${stats.boxOnly > 1 ? 's' : ''} en local'
                        ' (${stats.boxOnlySizeLabel})',
                    tooltip: '${stats.boxOnly} fichier(s) présent(s) uniquement sur Box',
                    color: const Color(0xFFFFEBEB),
                    textColor: const Color(0xFFB71C1C),
                  ),
                  const SizedBox(width: 6),
                ],
                if (stats.localOnly > 0)
                  _StatChip(
                    emoji: '💾',
                    label: '${stats.localOnly} absent${stats.localOnly > 1 ? 's' : ''} sur Box'
                        ' (${stats.localOnlySizeLabel})',
                    tooltip: '${stats.localOnly} fichier(s) présent(s) uniquement en local',
                    color: const Color(0xFFF3E8FF),
                    textColor: const Color(0xFF6A0DAD),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ── Badge récapitulatif sur dossier (replié ou non) ───────

class _FolderBadge extends StatelessWidget {
  final FolderSyncSummary summary;

  const _FolderBadge({required this.summary});

  @override
  Widget build(BuildContext context) {
    // Tout est synchronisé : petit check vert discret
    if (summary.allSynced) {
      return Container(
        width: 16, height: 16,
        decoration: const BoxDecoration(
          color: Color(0xFF2E7D32),
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: const Icon(Icons.check, size: 10, color: Colors.white),
      );
    }

    // Sinon : pastille colorée selon le statut dominant + compteur
    final dominant = summary.dominant;
    final count = switch (dominant) {
      SyncStatus.different => summary.different,
      SyncStatus.boxOnly   => summary.boxOnly,
      SyncStatus.localOnly => summary.localOnly,
      _ => 0,
    };

    return Tooltip(
      message: [
        if (summary.different > 0) '${summary.different} différent(s)',
        if (summary.boxOnly   > 0) '${summary.boxOnly} absent(s) en local',
        if (summary.localOnly > 0) '${summary.localOnly} absent(s) sur Box',
        if (summary.synced    > 0) '${summary.synced} synchronisé(s)',
      ].join(' · '),
      child: Container(
        height: 16,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        constraints: const BoxConstraints(minWidth: 16),
        decoration: BoxDecoration(
          color:        dominant.accentColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white, width: 1),
        ),
        alignment: Alignment.center,
        child: Text(
          count > 0 ? '$count' : dominant.emoji,
          style: const TextStyle(
            fontSize:   9,
            fontWeight: FontWeight.bold,
            color:      Colors.white,
            height:     1,
          ),
        ),
      ),
    );
  }
}

// ── Ligne d'un panneau (vue double) ────────────────────────

/// Une ligne appariée dans la vue double : le même nom peut exister
/// des deux côtés (souvent un fichier/dossier Box, comparé à deux
/// dossiers locaux différents) ou d'un seul côté (fichier présent
/// uniquement dans l'un des deux dossiers locaux, absent de Box).
/// État d'un panneau de la vue double : soit "Box" (navigation dans
/// l'arborescence Box), soit "Local" (navigation dans un dossier du
/// disque). Chaque panneau est totalement indépendant de l'autre.
/// Une ligne fusionnée dans la vue double : le même nom peut exister
/// des deux côtés (fichier/dossier commun) ou d'un seul (absent de
/// l'autre panneau → cellule grisée pour cette ligne, ce côté).
/// Un transfert mémorisé (marqué) mais pas encore exécuté, depuis la
/// vue double panneau. [sourceIsLeftPane] indique de quel panneau
/// provient [source] — la destination est déduite (l'autre panneau).
/// Action sélectionnable sur une ligne fusionnée de la vue double,
/// via le cycle circulaire de la colonne centrale.
enum _RowActionKind { none, transfer, delete }

/// Progression pendant l'exécution des actions de la vue double :
/// action en cours + compteur X/Y pour la barre de progression.
class _RowActionProgress {
  final String currentName;
  final String actionLabel;
  final int    done;
  final int    total;

  const _RowActionProgress({
    required this.currentName,
    required this.actionLabel,
    required this.done,
    required this.total,
  });

  double get fraction => total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
  String get label => '$actionLabel : $currentName ($done/$total)';
}

class _PairedRow {
  final String    name;
  final TreeNode? left;
  final TreeNode? right;

  const _PairedRow({required this.name, this.left, this.right});

  bool get isFolder => (left ?? right)?.isFolder ?? false;
}

/// Cellule d'une colonne de la vue double fusionnée. Si [node] est
/// null (absent de ce côté), affiche une version grisée basée sur
/// [reference] (l'autre côté) pour garder les deux colonnes alignées
/// et indiquer clairement ce qui manque.
class _PaneCell extends StatelessWidget {
  final TreeNode?     node;
  final TreeNode?     reference;
  final VoidCallback  onTap;
  final VoidCallback? onLongPress;

  const _PaneCell({
    required this.node,
    required this.reference,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final isMissing = node == null;
    final display   = node ?? reference;
    if (display == null) return const SizedBox.shrink();

    final status    = node?.syncStatus ?? SyncStatus.unknown;
    final hasStatus = !isMissing && status != SyncStatus.unknown && !display.isFolder;

    return InkWell(
      onTap:       onTap,
      onLongPress: onLongPress,
      child: Opacity(
        opacity: isMissing ? 0.38 : 1.0,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(
            children: [
              SizedBox(
                width: 28, height: 28,
                child: hasStatus
                    ? Container(
                        decoration: BoxDecoration(
                          color:  status.backgroundColor,
                          shape:  BoxShape.circle,
                          border: Border.all(
                            color: status.accentColor.withOpacity(0.5),
                            width: 1.2,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            display.isFolder ? '📁' : display.item.iconEmoji,
                            style: const TextStyle(fontSize: 15),
                          ),
                        ),
                      )
                    : Center(
                        child: Text(
                          display.isFolder
                              ? (display.isLocalOnly ? '💾' : '📁')
                              : display.item.iconEmoji,
                          style: TextStyle(
                            fontSize: 17,
                            color: isMissing ? Colors.grey[400] : null,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      display.item.name,
                      style: TextStyle(
                        fontSize:   12,
                        fontWeight: display.isFolder ? FontWeight.w600 : FontWeight.normal,
                        fontStyle:  (isMissing || display.isLocalOnly)
                            ? FontStyle.italic : FontStyle.normal,
                        color: isMissing
                            ? Colors.grey[400]
                            : (display.isLocalOnly
                                ? const Color(0xFF6A1B9A)
                                : (display.isFolder
                                    ? const Color(0xFF1E3A5F)
                                    : Colors.black87)),
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (!display.isFolder)
                      Text(
                        _fileInfoLabel(display),
                        style: TextStyle(
                          fontSize: 9,
                          color: isMissing ? Colors.grey[350] : Colors.grey[500],
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Formate "taille · date" pour l'affichage sous le nom du fichier.
  String _fileInfoLabel(TreeNode node) {
    final parts = <String>[];

    final b = node.item.size;
    if (b > 0) {
      final sizeStr = b < 1024
          ? '$b o'
          : b < 1024 * 1024
              ? '${(b / 1024).toStringAsFixed(1)} Ko'
              : b < 1024 * 1024 * 1024
                  ? '${(b / (1024 * 1024)).toStringAsFixed(1)} Mo'
                  : '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} Go';
      parts.add(sizeStr);
    }

    if (node.item.modifiedAt != null) {
      try {
        final dt = DateTime.parse(node.item.modifiedAt!).toLocal();
        parts.add(
          '${dt.day.toString().padLeft(2, '0')}/'
          '${dt.month.toString().padLeft(2, '0')}/${dt.year} '
          '${dt.hour.toString().padLeft(2, '0')}:'
          '${dt.minute.toString().padLeft(2, '0')}',
        );
      } catch (_) {}
    }

    return parts.join(' · ');
  }
}

class _PaneUiState {
  final bool   isBox;
  final String rootPath;      // uniquement pour un panneau Local
  List<TreeNode> items;
  bool loading;
  bool notFound;              // le chemin partagé n'existe pas ici

  /// Pour un panneau Local : ID du dossier Box lié (ancre de
  /// résolution), '0' = racine Box (non lié explicitement).
  String linkedBoxRootId;

  // Résolution du chemin partagé courant pour ce panneau
  String? resolvedBoxFolderId;  // si isBox
  String? resolvedLocalPath;    // si !isBox

  _PaneUiState._({
    required this.isBox,
    required this.rootPath,
    this.linkedBoxRootId = '0',
  })  : items    = [],
        loading  = true,
        notFound = false;

  factory _PaneUiState.box() => _PaneUiState._(isBox: true, rootPath: '');

  factory _PaneUiState.local(String rootPath, {String linkedBoxRootId = '0'}) =>
      _PaneUiState._(isBox: false, rootPath: rootPath, linkedBoxRootId: linkedBoxRootId);

  String get rootLabel =>
      isBox ? 'Racine Box' : (p.basename(rootPath).isEmpty ? rootPath : p.basename(rootPath));
}

/// Puce de sélection de source pour un panneau (Box / dossier local /
/// autre dossier via sélecteur).
class _SourceChip extends StatelessWidget {
  final String       label;
  final bool         selected;
  final VoidCallback onTap;

  const _SourceChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF0061D5) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? const Color(0xFF0061D5) : const Color(0xFFE0E6F0),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize:   10,
            fontWeight: FontWeight.w600,
            color:      selected ? Colors.white : const Color(0xFF1E3A5F),
          ),
        ),
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String emoji;
  final String label;
  final String tooltip;
  final Color  color;
  final Color  textColor;

  const _StatChip({
    required this.emoji,
    required this.label,
    required this.tooltip,
    required this.color,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color:        color,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 12)),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize:   11,
                fontWeight: FontWeight.w600,
                color:      textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

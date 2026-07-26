import 'dart:async';
// lib/screens/file_browser_screen.dart
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import '../models/box_item.dart';
import '../providers/app_providers.dart';
import '../services/crypto_repository.dart';
import '../services/box_repository.dart';
import '../widgets/file_list_tile.dart';
import '../widgets/status_bar.dart';
import '../widgets/upload_progress_overlay.dart';
import 'login_screen.dart';

class FileBrowserScreen extends ConsumerStatefulWidget {
  const FileBrowserScreen({super.key});

  @override
  ConsumerState<FileBrowserScreen> createState() => _FileBrowserScreenState();
}

class _FileBrowserScreenState extends ConsumerState<FileBrowserScreen> {
  static const _boxBlue = Color(0xFF0061D5);
  bool _isUploading = false;
  double _uploadProgress = 0.0;
  String? _uploadFileName;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(fileBrowserProvider.notifier).loadCurrentFolder();
    });
  }

  // ── Navigation retour Android ─────────────────────────────

  Future<void> _onWillPop() async {
    final browser = ref.read(fileBrowserProvider);
    if (browser.canGoBack) {
      ref.read(fileBrowserProvider.notifier).goBack();
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Retour à l\'accueil'),
        content: const Text('Revenir à la page principale ?\nVous serez déconnecté de Box.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Non')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Oui')),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(authNotifierProvider.notifier).logout();
      ref.read(fileBrowserProvider.notifier).reset();
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
        );
      }
    }
  }

  // ── Actions ───────────────────────────────────────────────

  Future<void> _upload() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: false);
    if (result == null || result.files.isEmpty) return;

    final file = File(result.files.single.path!);
    final folderId = ref.read(fileBrowserProvider).currentFolder.id;

    setState(() {
      _isUploading = true;
      _uploadProgress = 0.0;
      _uploadFileName = result.files.single.name;
    });
    ref.read(fileBrowserProvider.notifier).setStatus('⏳ Chiffrement et upload en cours…');

    try {
      final crypto = ref.read(cryptoRepositoryProvider);
      await crypto.uploadEncrypted(file, folderId);
      ref.read(fileBrowserProvider.notifier).setStatus('✅ ${result.files.single.name} uploadé et chiffré');
      await ref.read(fileBrowserProvider.notifier).loadCurrentFolder();
    } catch (e) {
      ref.read(fileBrowserProvider.notifier).setStatus('❌ Upload échoué : $e', isError: true);
    } finally {
      setState(() => _isUploading = false);
    }
  }

  // ── Téléchargement fichier ───────────────────────────────

  Future<void> _download(BoxItem item) async {
    ref.read(fileBrowserProvider.notifier)
        .setStatus('⏳ Téléchargement de ${item.name}…');
    try {
      final dir    = await getApplicationDocumentsDirectory();
      final outDir = '${dir.path}/Downloads';
      final crypto = ref.read(cryptoRepositoryProvider);
      final box    = ref.read(boxRepositoryProvider);

      File saved;
      if (item.encryptedBoxName != null) {
        saved = await crypto.downloadDecrypted(
            item.id, item.encryptedBoxName!, outDir);
      } else {
        saved = await box.downloadFile(item.id, item.name, outDir);
      }
      ref.read(fileBrowserProvider.notifier)
          .setStatus('✅ Enregistré dans ${saved.path}');
      await OpenFilex.open(saved.path);
    } catch (e) {
      ref.read(fileBrowserProvider.notifier)
          .setStatus('❌ Téléchargement échoué : $e', isError: true);
    }
  }

  // ── Téléchargement récursif dossier ───────────────────────

  final _folderDownloadKey = GlobalKey<_FolderDownloadDialogState>();

  Future<void> _downloadFolder(BoxItem folder) async {
    final dir    = await getApplicationDocumentsDirectory();
    final outDir = '${dir.path}/Downloads';
    final crypto = ref.read(cryptoRepositoryProvider);
    final box    = ref.read(boxRepositoryProvider);
    var cancelled = false;

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _FolderDownloadDialog(
        key:        _folderDownloadKey,
        folderName: folder.name,
        onCancel:   () { cancelled = true; Navigator.of(ctx).pop(); },
      ),
    );

    try {
      DownloadResult result;

      void progress(int done, int total, String path) {
        _folderDownloadKey.currentState?.update(done, total, path);
      }

      if (folder.encryptedBoxName != null) {
        result = await crypto.downloadFolderRecursiveDecrypted(
          folder.id, folder.encryptedBoxName!, outDir,
          onProgress: progress, isCancelled: () => cancelled,
        );
      } else {
        result = await box.downloadFolderRecursive(
          folder.id, folder.name, outDir,
          onProgress: progress, isCancelled: () => cancelled,
        );
      }

      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();

      ref.read(fileBrowserProvider.notifier).setStatus(
        cancelled
            ? '⚠️ Annulé (${result.doneFiles} fichier(s) téléchargé(s))'
            : result.summary,
        isError: !cancelled && result.hasErrors,
      );
    } catch (e) {
      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
      ref.read(fileBrowserProvider.notifier)
          .setStatus('❌ Erreur : $e', isError: true);
    }
  }


  Future<void> _confirmDelete(BoxItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Supprimer'),
        content: Text('Supprimer « ${item.name} » ?\nCette action est irréversible.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Supprimer', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(fileBrowserProvider.notifier).deleteItem(item);
    }
  }

  Future<void> _promptNewFolder() async {
    bool encrypted = false;
    final nameCtrl = TextEditingController();

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Nouveau dossier'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Nom du dossier'),
                autofocus: true,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Switch(
                    value: encrypted,
                    onChanged: (v) => setS(() => encrypted = v),
                    activeColor: _boxBlue,
                  ),
                  const SizedBox(width: 8),
                  const Text('Chiffrer le nom'),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, {'name': nameCtrl.text, 'encrypted': encrypted}),
              child: const Text('Créer'),
            ),
          ],
        ),
      ),
    );

    if (result == null || (result['name'] as String).trim().isEmpty) return;
    final name = (result['name'] as String).trim();
    if (result['encrypted'] == true) {
      await ref.read(fileBrowserProvider.notifier).createEncryptedFolder(name);
    } else {
      await ref.read(fileBrowserProvider.notifier).createFolder(name);
    }
  }

  Future<void> _promptRename(BoxItem item) async {
    final ctrl = TextEditingController(text: item.name);
    final result = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Renommer'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nouveau nom'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, ctrl.text),
            child: const Text('Renommer'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty && result.trim() != item.name) {
      await ref.read(fileBrowserProvider.notifier).renameItem(item, result.trim());
    }
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text('Voulez-vous vraiment vous déconnecter ?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Non')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Oui')),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(authNotifierProvider.notifier).logout();
      ref.read(fileBrowserProvider.notifier).reset();
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
        );
      }
    }
  }

  // ── Build ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final browser = ref.watch(fileBrowserProvider);
    final auth = ref.watch(authNotifierProvider);

    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) { if (!didPop) _onWillPop(); },
      child: Scaffold(
        backgroundColor: const Color(0xFFF0F4FF),
        body: SafeArea(
          child: Column(
            children: [
              // ── AppBar personnalisée ─────────────────────
              _AppHeader(
                folderName: browser.currentFolder.name,
                userLabel: auth.userLabel ?? '',
                userLogin: auth.userLogin ?? '',
                canGoBack: browser.canGoBack,
                onBack: () => ref.read(fileBrowserProvider.notifier).goBack(),
                onLogout: _logout,
                onRefresh: () => ref.read(fileBrowserProvider.notifier).refresh(),
              ),

              // ── Fil d'Ariane ──────────────────────────────
              if (browser.folderStack.length > 1)
                _BreadCrumb(stack: browser.folderStack),

              // ── Barre de statut ───────────────────────────
              if (browser.statusMessage != null)
                StatusBar(
                  message: browser.statusMessage!,
                  isError: browser.statusIsError,
                ),

              // ── Liste des items ───────────────────────────
              Expanded(
                child: browser.isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : browser.items.isEmpty
                        ? _EmptyFolder(onUpload: _upload)
                        : RefreshIndicator(
                            onRefresh: () async =>
                                ref.read(fileBrowserProvider.notifier).refresh(),
                            child: ListView.builder(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              itemCount: browser.items.length,
                              itemBuilder: (_, i) {
                                final item = browser.items[i];
                                return FileListTile(
                                  item: item,
                                  progress: browser.fileProgress[item.id],
                                  onTap: () {
                                    if (item.isFolder) {
                                      ref.read(fileBrowserProvider.notifier).openFolder(item);
                                    } else {
                                      _showFileActions(item);
                                    }
                                  },
                                  onLongPress: () => _showContextMenu(item),
                                );
                              },
                            ),
                          ),
              ),

              // ── Overlay upload ─────────────────────────────
              if (_isUploading)
                UploadProgressOverlay(
                  fileName: _uploadFileName ?? '',
                  progress: _uploadProgress,
                ),
            ],
          ),
        ),

        // ── FAB ───────────────────────────────────────────
        floatingActionButton: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FloatingActionButton.small(
              heroTag: 'fab_folder',
              onPressed: _promptNewFolder,
              backgroundColor: Colors.white,
              foregroundColor: _boxBlue,
              elevation: 2,
              child: const Icon(Icons.create_new_folder_outlined),
            ),
            const SizedBox(height: 10),
            FloatingActionButton(
              heroTag: 'fab_upload',
              onPressed: _isUploading ? null : _upload,
              backgroundColor: _boxBlue,
              foregroundColor: Colors.white,
              child: const Icon(Icons.upload_file),
            ),
          ],
        ),
      ),
    );
  }

  void _showFileActions(BoxItem item) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _FileActionsSheet(
        item:             item,
        onDownload:       () { Navigator.pop(context); _download(item); },
        onDownloadFolder: () { Navigator.pop(context); _downloadFolder(item); },
        onRename:         () { Navigator.pop(context); _promptRename(item); },
        onDelete:         () { Navigator.pop(context); _confirmDelete(item); },
      ),
    );
  }

  void _showContextMenu(BoxItem item) => _showFileActions(item);
}

// ── Widgets internes ──────────────────────────────────────

class _AppHeader extends StatelessWidget {
  final String folderName;
  final String userLabel;
  final String userLogin;
  final bool canGoBack;
  final VoidCallback onBack;
  final VoidCallback onLogout;
  final VoidCallback onRefresh;

  const _AppHeader({
    required this.folderName,
    required this.userLabel,
    required this.userLogin,
    required this.canGoBack,
    required this.onBack,
    required this.onLogout,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xFF0061D5),
        borderRadius: BorderRadius.only(
          bottomLeft: Radius.circular(20),
          bottomRight: Radius.circular(20),
        ),
      ),
      child: Row(
        children: [
          if (canGoBack)
            IconButton(
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_ios, color: Colors.white, size: 20),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            )
          else
            const SizedBox(width: 8),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  folderName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  userLabel.isNotEmpty ? userLabel : userLogin,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.8),
                    fontSize: 12,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),

          IconButton(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh, color: Colors.white),
            tooltip: 'Actualiser',
          ),
          IconButton(
            onPressed: onLogout,
            icon: const Icon(Icons.logout, color: Colors.white),
            tooltip: 'Déconnecter',
          ),
        ],
      ),
    );
  }
}

class _BreadCrumb extends StatelessWidget {
  final List<FolderEntry> stack;

  const _BreadCrumb({required this.stack});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: Colors.white,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: stack.length,
        separatorBuilder: (_, __) => const Icon(
          Icons.chevron_right,
          size: 16,
          color: Colors.grey,
        ),
        itemBuilder: (_, i) => Center(
          child: Text(
            stack[i].name,
            style: TextStyle(
              fontSize: 12,
              color: i == stack.length - 1
                  ? const Color(0xFF0061D5)
                  : Colors.grey[600],
              fontWeight: i == stack.length - 1
                  ? FontWeight.w600
                  : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyFolder extends StatelessWidget {
  final VoidCallback onUpload;

  const _EmptyFolder({required this.onUpload});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('📂', style: TextStyle(fontSize: 64)),
          const SizedBox(height: 12),
          const Text(
            'Dossier vide',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 8),
          Text(
            'Uploadez des fichiers avec le bouton ↑',
            style: TextStyle(color: Colors.grey[600], fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _FileActionsSheet extends StatelessWidget {
  final BoxItem      item;
  final VoidCallback onDownload;
  final VoidCallback onDownloadFolder;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const _FileActionsSheet({
    required this.item,
    required this.onDownload,
    required this.onDownloadFolder,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final isEncrypted = item.encryptedBoxName != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(
              color: Colors.grey[300],
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Text(item.iconEmoji, style: const TextStyle(fontSize: 28)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        [
                          if (item.size > 0) item.sizeHuman,
                          if (isEncrypted) '🔒 chiffré',
                        ].join(' · '),
                        style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 24),
          if (item.isFile) ...[
            ListTile(
              leading: const Icon(Icons.download, color: Color(0xFF0061D5)),
              title: const Text('Télécharger'),
              onTap: onDownload,
            ),
          ],
          if (item.isFolder) ...[
            ListTile(
              leading: const Icon(Icons.folder_zip_outlined,
                  color: Color(0xFF0061D5)),
              title: const Text('Télécharger le dossier'),
              subtitle: const Text('Récursif — tous les fichiers',
                  style: TextStyle(fontSize: 11)),
              onTap: onDownloadFolder,
            ),
          ],
          ListTile(
            leading: const Icon(Icons.edit, color: Colors.orange),
            title: const Text('Renommer'),
            onTap: onRename,
          ),
          ListTile(
            leading: const Icon(Icons.delete, color: Colors.red),
            title: const Text('Supprimer'),
            onTap: onDelete,
          ),
        ],
      ),
    );
  }
}

// ── Dialog progression téléchargement dossier ─────────────

class _FolderDownloadDialog extends StatefulWidget {
  final String       folderName;
  final VoidCallback onCancel;

  const _FolderDownloadDialog({
    super.key,
    required this.folderName,
    required this.onCancel,
  });

  @override
  State<_FolderDownloadDialog> createState() =>
      _FolderDownloadDialogState();
}

class _FolderDownloadDialogState extends State<_FolderDownloadDialog> {
  int    _done    = 0;
  int    _total   = 0;
  String _current = 'Analyse en cours…';

  void update(int done, int total, String currentPath) {
    if (mounted) {
      setState(() {
        _done    = done;
        _total   = total;
        _current = currentPath;
      });
    }
  }

  double get _progress =>
      _total > 0 ? (_done / _total).clamp(0.0, 1.0) : 0.0;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Titre
              Row(
                children: [
                  const Text('📁', style: TextStyle(fontSize: 28)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Téléchargement en cours',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          widget.folderName,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF0061D5),
                            fontWeight: FontWeight.w500,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Compteur fichiers
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _total > 0
                        ? '$_done / $_total fichier(s)'
                        : 'Analyse…',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (_total > 0)
                    Text(
                      '${(_progress * 100).toStringAsFixed(0)}%',
                      style: const TextStyle(
                        fontSize: 13,
                        color: Color(0xFF0061D5),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),

              // Barre de progression
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: _total > 0 ? _progress : null,
                  backgroundColor: const Color(0xFFE8EDF8),
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    Color(0xFF0061D5),
                  ),
                  minHeight: 8,
                ),
              ),
              const SizedBox(height: 12),

              // Fichier courant
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F7FF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _current,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey[600],
                    fontFamily: 'monospace',
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 2,
                ),
              ),
              const SizedBox(height: 20),

              // Bouton annuler
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: widget.onCancel,
                  icon:  const Icon(Icons.stop, size: 18),
                  label: const Text('Annuler'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: const BorderSide(color: Colors.red),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

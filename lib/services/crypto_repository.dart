// lib/services/crypto_repository.dart
//
// Couche transparente : applique CryptoService sur les items Box.
// Upload : chiffre contenu + nom avant envoi.
// Download : déchiffre contenu + nom après réception.
// Listing : déchiffre les noms affichés à l'utilisateur.
//
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import '../models/box_item.dart';
import 'box_repository.dart';
import 'crypto_service.dart';

class CryptoRepository {
  final BoxRepository _base;
  final CryptoService _crypto;

  CryptoRepository({required BoxRepository base, required CryptoService crypto})
      : _base   = base,
        _crypto = crypto;

  // ── Listing avec déchiffrement des noms ──────────────────

  Future<List<BoxItem>> getFolderItemsDecrypted(String folderId) async {
    final items = await _base.getFolderItems(folderId);
    return items.map(_decryptItem).toList();
  }

  BoxItem _decryptItem(BoxItem item) {
    // Helper : extraire extension depuis un nom quelconque
    String? _ext(String n) {
      final d = n.lastIndexOf('.');
      return (d > 0 && d < n.length - 1) ? n.substring(d + 1) : null;
    }

    final meta = _crypto.decryptItemName(item.name, item.isFolder);
    if (meta == null) {
      // Nom non chiffré : recalculer quand même l'extension depuis le nom brut
      final rawExt = _ext(item.name);
      return rawExt != null ? item.copyWith(extension: rawExt) : item;
    }

    // Recalculer l'extension depuis le nom déchiffré — voir la même
    // correction dans tree_provider._entryToNode pour le détail.
    final decryptedName = meta.originalName;
    final dot = decryptedName.lastIndexOf('.');
    final newExt = (dot > 0 && dot < decryptedName.length - 1)
        ? decryptedName.substring(dot + 1)
        : null;

    if (item.isFolder) {
      return item.copyWith(
        name:             decryptedName,
        encryptedBoxName: item.name,
        extension:        newExt,
        clearExtension:   newExt == null,
      );
    } else {
      return item.copyWith(
        name:             decryptedName,
        modifiedAt:       meta.modifiedAt ?? item.modifiedAt,
        encryptedBoxName: item.name,
        extension:        newExt,
        clearExtension:   newExt == null,
      );
    }
  }

  // ── Upload chiffré ────────────────────────────────────────

  Future<BoxItem> uploadEncrypted(File file, String parentFolderId) async {
    final plain  = await file.readAsBytes();
    final stat   = await file.stat();
    final dateMs = stat.modified.millisecondsSinceEpoch;

    // Chiffrer le contenu
    final cipher  = _crypto.cryptContent(plain);

    // Chiffrer le nom (encode=0 + date)
    final encName = _crypto.cryptFileName(p.basename(file.path), dateMs);

    return _base.uploadBytes(cipher, encName, parentFolderId);
  }

  // ── Download + déchiffrement ──────────────────────────────

  Future<File> downloadDecrypted(
    String fileId,
    String encryptedBoxName,
    String outputDir, {
    void Function(int received, int total)? onProgress,
    DateTime? modifiedAt,
  }) async {
    // Déchiffrer le nom pour connaître l'extension ET la date serveur
    final meta = _crypto.decryptItemName(encryptedBoxName, false);
    final originalName = meta?.originalName ?? encryptedBoxName;

    // Télécharger les bytes chiffrés (avec suivi de progression)
    final cipher = await _base.downloadBytes(fileId, onProgress: onProgress);

    // Déchiffrer le contenu
    final plain  = _crypto.decryptContent(cipher);

    // Écrire sur disque
    final dir = Directory(outputDir);
    await dir.create(recursive: true);
    final outFile = File(p.join(outputDir, originalName));
    await outFile.writeAsBytes(plain);

    // Affecter la date de modification du serveur au fichier local
    // (priorité au paramètre explicite, sinon celle encodée dans le
    // nom chiffré, ex: pour rester fidèle à la date d'origine du
    // fichier plutôt qu'à l'heure du téléchargement).
    final effectiveDate = modifiedAt ??
        (meta?.modifiedAt != null ? DateTime.tryParse(meta!.modifiedAt!) : null);
    if (effectiveDate != null) {
      try { await outFile.setLastModified(effectiveDate); } catch (_) {}
    }

    return outFile;
  }

  // ── Création dossier chiffré ──────────────────────────────

  Future<BoxItem> createEncryptedFolder(String name, String parentId) async {
    final encName = _crypto.cryptDirectory(name);
    return _base.createFolder(encName, parentId);
  }

  // ── Dossier non chiffré (normal) ─────────────────────────

  Future<BoxItem> createFolder(String name, String parentId) =>
      _base.createFolder(name, parentId);
  // ── Download récursif chiffré ─────────────────────────────
  //
  // Identique à BoxRepository.downloadFolderRecursive mais
  // déchiffre les noms de fichiers/dossiers ET le contenu à la volée.
  //
  Future<DownloadResult> downloadFolderRecursiveDecrypted(
    String folderId,
    String encFolderName,
    String outputDir, {
    void Function(int done, int total, String currentPath)? onProgress,
    bool Function()? isCancelled,
  }) async {
    // Déchiffrer le nom du dossier racine
    final rootName = _crypto.decryptItemName(encFolderName, true)?.originalName
        ?? encFolderName;

    final counter = _CryptoFileCounter();
    await _countFilesDecrypted(folderId, counter);
    final total = counter.count;

    final destDir = p.join(outputDir, rootName);
    final done    = _CryptoFileCounter();
    final errors  = <String>[];

    await _downloadFolderDecrypted(
      folderId:    folderId,
      outputDir:   destDir,
      done:        done,
      total:       total,
      errors:      errors,
      onProgress:  onProgress,
      isCancelled: isCancelled,
    );

    return DownloadResult(
      destPath:   destDir,
      totalFiles: total,
      doneFiles:  done.count,
      errors:     errors,
    );
  }

  Future<void> _countFilesDecrypted(
    String folderId,
    _CryptoFileCounter counter,
  ) async {
    final items = await _base.getFolderItems(folderId);
    for (final item in items) {
      if (item.isFile) {
        counter.count++;
      } else if (item.isFolder) {
        await _countFilesDecrypted(item.id, counter);
      }
    }
  }

  Future<void> _downloadFolderDecrypted({
    required String   folderId,
    required String   outputDir,
    required _CryptoFileCounter done,
    required int      total,
    required List<String> errors,
    void Function(int done, int total, String path)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return;

    await Directory(outputDir).create(recursive: true);
    final items = await _base.getFolderItems(folderId);

    for (final item in items) {
      if (isCancelled?.call() == true) return;

      if (item.isFile) {
        // Déchiffrer le nom pour l'affichage + le fichier de sortie
        final meta         = _crypto.decryptItemName(item.name, false);
        final displayName  = meta?.originalName ?? item.name;
        final encBoxName   = item.name;

        try {
          onProgress?.call(done.count, total, displayName);

          // Télécharger + déchiffrer le contenu
          final cipher = await _base.downloadBytes(item.id);
          final plain  = _crypto.decryptContent(cipher);

          final outFile = File(p.join(outputDir, displayName));
          await outFile.writeAsBytes(plain);

          // Affecter la date de modification du serveur au fichier local
          if (meta?.modifiedAt != null) {
            final dt = DateTime.tryParse(meta!.modifiedAt!);
            if (dt != null) {
              try { await outFile.setLastModified(dt); } catch (_) {}
            }
          }

          done.count++;
          onProgress?.call(done.count, total, displayName);
        } catch (e) {
          errors.add('$displayName: $e');
          done.count++;
        }
      } else if (item.isFolder) {
        // Déchiffrer le nom du sous-dossier
        final meta       = _crypto.decryptItemName(item.name, true);
        final plainName  = meta?.originalName ?? item.name;
        final subDir     = p.join(outputDir, plainName);

        await _downloadFolderDecrypted(
          folderId:    item.id,
          outputDir:   subDir,
          done:        done,
          total:       total,
          errors:      errors,
          onProgress:  onProgress,
          isCancelled: isCancelled,
        );
      }
    }
  }
}


class _CryptoFileCounter {
  int count = 0;
}

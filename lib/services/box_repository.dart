// lib/services/box_repository.dart
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import '../models/box_item.dart';
import 'constants.dart';
import 'auth_service.dart';

class BoxRepository {
  final Dio _dio;
  final AuthService _auth;

  BoxRepository({required Dio dio, required AuthService auth})
      : _dio = dio,
        _auth = auth;

  Future<Options> _authOptions() async {
    final token = await _auth.ensureValidToken();
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  // ── Listing ───────────────────────────────────────────────

  Future<List<BoxItem>> getFolderItems(String folderId) async {
    final opts = await _authOptions();
    final allItems = <BoxItem>[];
    int offset = 0;

    while (true) {
      final resp = await _dio.get(
        '${BoxConstants.apiBase}/folders/$folderId/items',
        queryParameters: {
          'limit': 100,
          'offset': offset,
          'fields': 'id,name,type,size,modified_at,sha1,sequence_id',
        },
        options: opts,
      );
      final data = resp.data as Map<String, dynamic>;
      final entries = (data['entries'] as List<dynamic>? ?? []);
      allItems.addAll(entries.map((e) => BoxItem.fromJson(e as Map<String, dynamic>)));
      final total = (data['total_count'] as num?)?.toInt() ?? 0;
      if (allItems.length >= total) break;
      offset += 100;
    }
    return allItems;
  }

  // ── Fichier info ──────────────────────────────────────────

  Future<BoxItem> getFileInfo(String fileId) async {
    final opts = await _authOptions();
    final resp = await _dio.get(
      '${BoxConstants.apiBase}/files/$fileId',
      queryParameters: {'fields': 'id,name,type,size,modified_at,sha1'},
      options: opts,
    );
    return BoxItem.fromJson(resp.data as Map<String, dynamic>);
  }

  // ── Upload ────────────────────────────────────────────────

  Future<BoxItem> uploadFile(
    File file,
    String parentFolderId, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final token = await _auth.ensureValidToken();
    final fileName = p.basename(file.path);
    final bytes = await file.readAsBytes();

    final formData = FormData.fromMap({
      'attributes': MultipartFile.fromString(
        '{"name":"$fileName","parent":{"id":"$parentFolderId"}}',
        filename: 'attributes',
        contentType: DioMediaType.parse('application/json'),
      ),
      'file': MultipartFile.fromBytes(
        bytes,
        filename: fileName,
      ),
    });

    final resp = await _dio.post(
      '${BoxConstants.uploadUrl}/api/2.0/files/content',
      data: formData,
      options: Options(headers: {'Authorization': 'Bearer $token'}),
      onSendProgress: onProgress,
    );

    final entries = (resp.data['entries'] as List<dynamic>? ?? []);
    if (entries.isEmpty) throw Exception('Upload : réponse vide');
    return BoxItem.fromJson(entries.first as Map<String, dynamic>);
  }

  /// Upload avec contenu binaire déjà en mémoire (pour le chiffrement).
  Future<BoxItem> uploadBytes(
    Uint8List bytes,
    String fileName,
    String parentFolderId,
  ) async {
    final token = await _auth.ensureValidToken();

    final formData = FormData.fromMap({
      'attributes': MultipartFile.fromString(
        '{"name":"$fileName","parent":{"id":"$parentFolderId"}}',
        filename: 'attributes',
        contentType: DioMediaType.parse('application/json'),
      ),
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
    });

    final resp = await _dio.post(
      '${BoxConstants.uploadUrl}/api/2.0/files/content',
      data: formData,
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );

    final entries = (resp.data['entries'] as List<dynamic>? ?? []);
    if (entries.isEmpty) throw Exception('Upload : réponse vide');
    return BoxItem.fromJson(entries.first as Map<String, dynamic>);
  }

  // ── Download ──────────────────────────────────────────────

  Future<File> downloadFile(
    String fileId,
    String fileName,
    String outputDir, {
    void Function(int received, int total)? onProgress,
    DateTime? modifiedAt,
  }) async {
    final opts = await _authOptions();
    final outPath = p.join(outputDir, fileName);
    await _dio.download(
      '${BoxConstants.apiBase}/files/$fileId/content',
      outPath,
      options: opts,
      onReceiveProgress: onProgress,
    );
    final file = File(outPath);
    if (modifiedAt != null) {
      try { await file.setLastModified(modifiedAt); } catch (_) {}
    }
    return file;
  }

  Future<Uint8List> downloadBytes(
    String fileId, {
    void Function(int received, int total)? onProgress,
  }) async {
    final opts = await _authOptions();
    final resp = await _dio.get(
      '${BoxConstants.apiBase}/files/$fileId/content',
      options: opts..responseType = ResponseType.bytes,
      onReceiveProgress: onProgress,
    );
    return Uint8List.fromList(resp.data as List<int>);
  }

  // ── Suppression ───────────────────────────────────────────

  Future<void> deleteFile(String fileId) async {
    final opts = await _authOptions();
    await _dio.delete(
      '${BoxConstants.apiBase}/files/$fileId',
      options: opts,
    );
  }

  Future<void> deleteFolder(String folderId) async {
    final opts = await _authOptions();
    await _dio.delete(
      '${BoxConstants.apiBase}/folders/$folderId',
      queryParameters: {'recursive': 'true'},
      options: opts,
    );
  }

  // ── Création dossier ──────────────────────────────────────

  Future<BoxItem> createFolder(String name, String parentId) async {
    final opts = await _authOptions();
    final resp = await _dio.post(
      '${BoxConstants.apiBase}/folders',
      data: {'name': name, 'parent': {'id': parentId}},
      options: opts,
    );
    return BoxItem.fromJson(resp.data as Map<String, dynamic>);
  }

  // ── Renommage / déplacement ───────────────────────────────

  Future<void> renameItem(BoxItem item, String newName) async {
    final opts = await _authOptions();
    final kind = item.isFolder ? 'folders' : 'files';
    await _dio.put(
      '${BoxConstants.apiBase}/$kind/${item.id}',
      data: {'name': newName},
      options: opts,
    );
  }

  Future<void> moveItem(BoxItem item, String destFolderId) async {
    final opts = await _authOptions();
    final kind = item.isFolder ? 'folders' : 'files';
    await _dio.put(
      '${BoxConstants.apiBase}/$kind/${item.id}',
      data: {'parent': {'id': destFolderId}},
      options: opts,
    );
  }

  // ── Recherche ─────────────────────────────────────────────

  Future<List<BoxItem>> search(String query) async {
    final opts = await _authOptions();
    final resp = await _dio.get(
      '${BoxConstants.apiBase}/search',
      queryParameters: {
        'query': query,
        'limit': 50,
        'fields': 'id,name,type,size,modified_at,sha1',
      },
      options: opts,
    );
    final entries = (resp.data['entries'] as List<dynamic>? ?? []);
    return entries.map((e) => BoxItem.fromJson(e as Map<String, dynamic>)).toList();
  }

  // ── Utilisateur courant ───────────────────────────────────

  Future<BoxItem> getCurrentUser() async {
    final opts = await _authOptions();
    final resp = await _dio.get(
      '${BoxConstants.apiBase}/users/me',
      options: opts,
    );
    final d = resp.data as Map<String, dynamic>;
    return BoxItem(id: d['id'] as String, name: d['name'] as String, type: 'user');
  }
  // ── Download récursif (dossier entier) ────────────────────
  //
  // Télécharge récursivement tous les fichiers d'un dossier Box
  // dans outputDir/nomDossier/, en recréant l'arborescence locale.
  // onProgress(fichierActuel, total, cheminRelatif) permet de suivre
  // la progression dans l'UI.
  //
  Future<DownloadResult> downloadFolderRecursive(
    String folderId,
    String folderName,
    String outputDir, {
    void Function(int done, int total, String currentPath)? onProgress,
    bool Function()? isCancelled,
  }) async {
    // 1. Compter le total de fichiers d'abord (pour la barre de progression)
    final counter = _FileCounter();
    await _countFiles(folderId, counter);
    final total = counter.count;

    // 2. Télécharger récursivement
    final destDir = p.join(outputDir, folderName);
    final done    = _FileCounter();
    final errors  = <String>[];

    await _downloadFolder(
      folderId:  folderId,
      outputDir: destDir,
      done:      done,
      total:     total,
      errors:    errors,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );

    return DownloadResult(
      destPath:   destDir,
      totalFiles: total,
      doneFiles:  done.count,
      errors:     errors,
    );
  }

  Future<void> _countFiles(String folderId, _FileCounter counter) async {
    final items = await getFolderItems(folderId);
    for (final item in items) {
      if (item.isFile) {
        counter.count++;
      } else if (item.isFolder) {
        await _countFiles(item.id, counter);
      }
    }
  }

  Future<void> _downloadFolder({
    required String   folderId,
    required String   outputDir,
    required _FileCounter done,
    required int      total,
    required List<String> errors,
    void Function(int done, int total, String path)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return;

    await Directory(outputDir).create(recursive: true);
    final items = await getFolderItems(folderId);

    for (final item in items) {
      if (isCancelled?.call() == true) return;

      if (item.isFile) {
        try {
          final outPath = p.join(outputDir, item.name);
          onProgress?.call(done.count, total, item.name);
          await downloadFile(item.id, item.name, outputDir);
          done.count++;
          onProgress?.call(done.count, total, item.name);
        } catch (e) {
          errors.add('${item.name}: $e');
          done.count++;
        }
      } else if (item.isFolder) {
        final subDir = p.join(outputDir, item.name);
        await _downloadFolder(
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


// ── Helpers ───────────────────────────────────────────────

class _FileCounter {
  int count = 0;
}

class DownloadResult {
  final String       destPath;
  final int          totalFiles;
  final int          doneFiles;
  final List<String> errors;

  const DownloadResult({
    required this.destPath,
    required this.totalFiles,
    required this.doneFiles,
    required this.errors,
  });

  bool get hasErrors  => errors.isNotEmpty;
  bool get isComplete => doneFiles >= totalFiles;

  String get summary {
    if (!hasErrors) return '✅ $doneFiles fichier(s) téléchargé(s)';
    return '⚠️ $doneFiles/$totalFiles téléchargé(s), ${errors.length} erreur(s)';
  }
}

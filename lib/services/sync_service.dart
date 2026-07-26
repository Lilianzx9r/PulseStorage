// lib/services/sync_service.dart
// Comparaison bidirectionnelle Box ↔ disque local

import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../models/box_item.dart';
import '../models/sync_status.dart';

// ── Statistiques de synchronisation ──────────────────────

class SyncStats {
  final int synced;       // identiques des deux côtés
  final int different;    // présents des deux côtés mais différents
  final int boxOnly;      // présents uniquement sur Box
  final int localOnly;    // présents uniquement sur le disque
  final int totalSize;    // octets totaux occupés sur Box (tous fichiers)
  final int boxOnlySize;  // octets Box uniquement
  final int localOnlySize;// octets locaux uniquement

  const SyncStats({
    this.synced        = 0,
    this.different     = 0,
    this.boxOnly       = 0,
    this.localOnly     = 0,
    this.totalSize     = 0,
    this.boxOnlySize   = 0,
    this.localOnlySize = 0,
  });

  int get total => synced + different + boxOnly + localOnly;

  SyncStats operator +(SyncStats o) => SyncStats(
    synced:         synced         + o.synced,
    different:      different      + o.different,
    boxOnly:        boxOnly        + o.boxOnly,
    localOnly:      localOnly      + o.localOnly,
    totalSize:      totalSize      + o.totalSize,
    boxOnlySize:    boxOnlySize    + o.boxOnlySize,
    localOnlySize:  localOnlySize  + o.localOnlySize,
  );

  String formatSize(int bytes) {
    if (bytes <= 0)              return '0 o';
    if (bytes < 1024)            return '$bytes o';
    if (bytes < 1024 * 1024)    return '${(bytes / 1024).toStringAsFixed(1)} Ko';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} Mo';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} Go';
  }

  String get totalSizeLabel    => formatSize(totalSize);
  String get boxOnlySizeLabel  => formatSize(boxOnlySize);
  String get localOnlySizeLabel=> formatSize(localOnlySize);
}

// ── Service ───────────────────────────────────────────────

class SyncService {

  // ── Comparaison d'un fichier ──────────────────────────────

  Future<SyncStatus> compareItem(
    BoxItem boxItem,
    String  localFolder,
  ) async {
    if (boxItem.isFolder || localFolder.isEmpty) return SyncStatus.unknown;

    final localPath = p.join(localFolder, boxItem.name);
    final localFile = File(localPath);

    if (!localFile.existsSync()) return SyncStatus.boxOnly;

    final localStat = localFile.statSync();
    if (localStat.size != boxItem.size) return SyncStatus.different;

    if (boxItem.sha1 != null && boxItem.sha1!.isNotEmpty) {
      final localHash = await _sha1File(localFile);
      if (localHash.toLowerCase() != boxItem.sha1!.toLowerCase()) {
        return SyncStatus.different;
      }
    }
    return SyncStatus.synced;
  }

  // ── Comparaison d'un dossier complet ─────────────────────
  // Retourne (Map<nom→status>, stats du dossier)

  Future<(Map<String, SyncStatus>, SyncStats)> compareFolder(
    List<BoxItem> boxItems,
    String        localFolder,
  ) async {
    final result   = <String, SyncStatus>{};
    var   stats    = const SyncStats();
    final localDir = Directory(localFolder);

    // ── Côté Box ──────────────────────────────────────────
    for (final item in boxItems) {
      if (!item.isFile) continue;

      final status  = localFolder.isNotEmpty
          ? await compareItem(item, localFolder)
          : SyncStatus.boxOnly;
      result[item.name] = status;

      switch (status) {
        case SyncStatus.synced:
          stats = SyncStats(
            synced:    stats.synced + 1,
            different: stats.different,
            boxOnly:   stats.boxOnly,
            localOnly: stats.localOnly,
            totalSize: stats.totalSize + item.size,
            boxOnlySize:   stats.boxOnlySize,
            localOnlySize: stats.localOnlySize,
          );
        case SyncStatus.different:
          stats = SyncStats(
            synced:    stats.synced,
            different: stats.different + 1,
            boxOnly:   stats.boxOnly,
            localOnly: stats.localOnly,
            totalSize: stats.totalSize + item.size,
            boxOnlySize:   stats.boxOnlySize,
            localOnlySize: stats.localOnlySize,
          );
        case SyncStatus.boxOnly:
          stats = SyncStats(
            synced:    stats.synced,
            different: stats.different,
            boxOnly:   stats.boxOnly + 1,
            localOnly: stats.localOnly,
            totalSize: stats.totalSize + item.size,
            boxOnlySize:   stats.boxOnlySize + item.size,
            localOnlySize: stats.localOnlySize,
          );
        default:
          break;
      }
    }

    // ── Côté local uniquement ─────────────────────────────
    if (localDir.existsSync()) {
      final boxNames = boxItems.map((i) => i.name).toSet();
      try {
        for (final entity in localDir.listSync()) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          if (name.startsWith('.') || name.startsWith('__pulsestorage')) {
            continue;
          }
          if (boxNames.contains(name)) continue;

          result[name] = SyncStatus.localOnly;
          final size   = entity.statSync().size;
          stats = SyncStats(
            synced:    stats.synced,
            different: stats.different,
            boxOnly:   stats.boxOnly,
            localOnly: stats.localOnly + 1,
            totalSize: stats.totalSize,
            boxOnlySize:   stats.boxOnlySize,
            localOnlySize: stats.localOnlySize + size,
          );
        }
      } catch (_) {}
    }

    return (result, stats);
  }

  // ── Stats globales récursives ─────────────────────────────

  Future<SyncStats> computeGlobalStats(
    List<BoxItem> allBoxItems,
    String        localFolder,
  ) async {
    final (_, stats) = await compareFolder(allBoxItems, localFolder);
    return stats;
  }

  // ── Liste des entrées local-only (fichiers ET dossiers) ───

  List<FileSystemEntity> listLocalOnlyEntries(
    String      localDirPath,
    Set<String> boxNames,
  ) {
    final dir = Directory(localDirPath);
    if (!dir.existsSync()) return [];

    final result = <FileSystemEntity>[];
    try {
      for (final entity in dir.listSync()) {
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        if (name.startsWith('__pulsestorage')) continue;
        if (boxNames.contains(name)) continue;
        result.add(entity);
      }
    } catch (_) {}
    return result;
  }

  Future<String> _sha1File(File f) async {
    final bytes  = await f.readAsBytes();
    final digest = sha1.convert(bytes);
    return digest.toString();
  }
}

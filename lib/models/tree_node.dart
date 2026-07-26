// lib/models/tree_node.dart
// Nœud de l'arborescence affichée dans l'explorateur

import 'box_item.dart';
import 'sync_status.dart';

class TreeNode {
  BoxItem          item;          // mutable : peut être mis à jour après upload
  final int        depth;         // niveau d'indentation (0 = racine)
  bool             expanded;      // dossier ouvert ?
  bool             loading;       // chargement en cours
  List<TreeNode>   children;
  SyncStatus       syncStatus;
  ItemAction       selectedAction;
  bool             actionRunning; // sablier en cours

  /// Chemin relatif depuis la racine, basé sur les noms déchiffrés
  /// (ex: "Documents/2024/rapport.pdf"). Utilisé pour retrouver le
  /// dossier local correspondant.
  String           relPath;

  /// true si ce nœud représente un fichier/dossier présent UNIQUEMENT
  /// sur le disque local (absent de Box). `item.id` est alors un
  /// identifiant synthétique "local::<relPath>".
  bool             isLocalOnly;

  /// Chemin complet sur le disque local (renseigné pour les nœuds
  /// locaux-only, et utile pour l'aperçu direct sans téléchargement).
  String?          localPath;

  TreeNode({
    required this.item,
    required this.depth,
    this.expanded       = false,
    this.loading        = false,
    this.children       = const [],
    this.syncStatus     = SyncStatus.unknown,
    this.selectedAction = ItemAction.none,
    this.actionRunning  = false,
    this.relPath        = '',
    this.isLocalOnly    = false,
    this.localPath,
  });

  bool get isFolder    => item.isFolder;
  bool get isFile      => item.isFile;
  bool get hasChildren => children.isNotEmpty;
  bool get hasAction   => selectedAction != ItemAction.none;

  /// Actions disponibles dans le CYCLE d'icônes (clic sur l'icône).
  /// "Ouvrir" (prévisualiser) n'en fait pas partie : il est déclenché
  /// par un tap sur le nom du fichier, et listé séparément dans le
  /// menu contextuel via [contextMenuActions].
  /// Les actions proposées dépendent du [syncStatus] : un fichier
  /// déjà identique des deux côtés (synced) n'a pas besoin d'upload
  /// ni de retéléchargement explicite, mais conserve les actions de
  /// gestion serveur (suppression, renommage, transfert, comparer).
  List<ItemAction> availableActions() {
    // Élément présent uniquement sur le disque local : seule l'action
    // "Uploader vers Box" a du sens (fichier ou dossier entier).
    if (isLocalOnly) {
      return [ItemAction.upload, ItemAction.compare];
    }

    if (isFolder) {
      return [
        ItemAction.download,
        ItemAction.deleteBox,
        ItemAction.rename,
        ItemAction.transferBox,
      ];
    }

    final acts = <ItemAction>[];
    // Télécharger n'a d'intérêt que si le fichier n'est pas déjà
    // identique localement (sinon c'est redondant).
    if (syncStatus != SyncStatus.synced) {
      acts.add(ItemAction.download);
    }
    if (syncStatus == SyncStatus.different) {
      acts.add(ItemAction.upload);
    }
    acts.add(ItemAction.deleteBox);
    acts.add(ItemAction.rename);
    acts.add(ItemAction.compare);
    acts.add(ItemAction.transferBox);
    return acts;
  }

  /// Actions affichées dans le menu contextuel (appui long).
  /// Pour les fichiers, "Ouvrir" est ajouté en première position.
  List<ItemAction> contextMenuActions() {
    final acts = availableActions();
    if (isFile) {
      return [ItemAction.open, ...acts];
    }
    return acts;
  }

  /// Cycle vers l'action suivante (clic sur icône)
  void cycleAction() {
    final acts = availableActions();
    if (acts.isEmpty) { selectedAction = ItemAction.none; return; }
    final idx = acts.indexOf(selectedAction);
    if (idx == -1 || idx == acts.length - 1) {
      selectedAction = ItemAction.none;
    } else {
      selectedAction = acts[idx + 1];
    }
  }

  /// Remet à zéro l'action (double-clic)
  void resetAction() => selectedAction = ItemAction.none;

  /// Agrège récursivement le statut de synchronisation de tous les
  /// fichiers descendants déjà chargés en mémoire (qu'ils soient
  /// visibles/dépliés ou non). Retourne un résumé compact utilisé
  /// pour afficher un badge sur les dossiers, même repliés.
  FolderSyncSummary folderSyncSummary() {
    var synced = 0, different = 0, boxOnly = 0, localOnly = 0;

    void walk(List<TreeNode> nodes) {
      for (final n in nodes) {
        if (n.isFile) {
          switch (n.syncStatus) {
            case SyncStatus.synced:    synced++;    break;
            case SyncStatus.different: different++; break;
            case SyncStatus.boxOnly:   boxOnly++;   break;
            case SyncStatus.localOnly: localOnly++; break;
            case SyncStatus.unknown:                break;
          }
        }
        if (n.children.isNotEmpty) walk(n.children);
      }
    }

    walk(children);
    return FolderSyncSummary(
      synced:    synced,
      different: different,
      boxOnly:   boxOnly,
      localOnly: localOnly,
    );
  }

  TreeNode copyWith({
    BoxItem?         item,
    bool?            expanded,
    bool?            loading,
    List<TreeNode>?  children,
    SyncStatus?      syncStatus,
    ItemAction?      selectedAction,
    bool?            actionRunning,
    String?          relPath,
    bool?            isLocalOnly,
    String?          localPath,
  }) => TreeNode(
    item:           item           ?? this.item,
    depth:          depth,
    expanded:       expanded       ?? this.expanded,
    loading:        loading        ?? this.loading,
    children:       children       ?? this.children,
    syncStatus:     syncStatus     ?? this.syncStatus,
    selectedAction: selectedAction ?? this.selectedAction,
    actionRunning:  actionRunning  ?? this.actionRunning,
    relPath:        relPath        ?? this.relPath,
    isLocalOnly:    isLocalOnly    ?? this.isLocalOnly,
    localPath:      localPath      ?? this.localPath,
  );
}

/// Résumé agrégé du statut de synchronisation des fichiers contenus
/// dans un dossier (récursif), utilisé pour afficher un badge même
/// quand le dossier est replié.
class FolderSyncSummary {
  final int synced;
  final int different;
  final int boxOnly;
  final int localOnly;

  const FolderSyncSummary({
    this.synced    = 0,
    this.different = 0,
    this.boxOnly   = 0,
    this.localOnly = 0,
  });

  int get total => synced + different + boxOnly + localOnly;
  bool get hasIssues => different > 0 || boxOnly > 0 || localOnly > 0;
  bool get isEmpty => total == 0;
  bool get allSynced => total > 0 && synced == total;

  /// Statut "dominant" à afficher si on ne veut qu'un seul badge :
  /// priorité aux différences, puis absences, puis synced.
  SyncStatus get dominant {
    if (different > 0) return SyncStatus.different;
    if (boxOnly > 0)   return SyncStatus.boxOnly;
    if (localOnly > 0) return SyncStatus.localOnly;
    if (synced > 0)    return SyncStatus.synced;
    return SyncStatus.unknown;
  }
}

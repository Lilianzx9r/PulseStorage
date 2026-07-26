// lib/models/box_item.dart

class BoxItem {
  final String id;
  final String name;
  final String type; // 'file' | 'folder'
  final int size;
  final String? modifiedAt;
  final String? createdAt;
  final String? extension;
  final String? sha1;
  final String? encryptedBoxName;

  const BoxItem({
    required this.id,
    required this.name,
    required this.type,
    this.size = 0,
    this.modifiedAt,
    this.createdAt,
    this.extension,
    this.sha1,
    this.encryptedBoxName,
  });

  bool get isFolder => type == 'folder';
  bool get isFile => type == 'file';

  /// Détection défensive : le nom porte une extension de fichier
  /// reconnue, ce qui est un fort indice que c'est un fichier même
  /// si `type` indique (à tort) 'folder' — protège l'affichage en
  /// cas de cache corrompu, sans changer la logique métier (qui,
  /// elle, continue de se fier à `type`/`isFolder`).
  static const _knownFileExtensions = {
    'pdf', 'doc', 'docx', 'odt', 'rtf',
    'xls', 'xlsx', 'csv', 'ods',
    'ppt', 'pptx', 'odp', 'key',
    'txt', 'md', 'log',
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'svg', 'ico',
    'tiff', 'tif',
    'mp4', 'mkv', 'avi', 'mov', 'wmv', 'flv', 'webm',
    'mp3', 'wav', 'ogg', 'flac', 'aac', 'm4a',
    'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz',
    'json', 'xml', 'yaml', 'yml',
    'ini', 'conf', 'cfg', 'env',
    'php', 'py', 'java', 'jar',
    'js', 'ts', 'dart', 'kt',
    'c', 'cpp', 'h', 'cs',
    'html', 'htm', 'css',
    'sql', 'db', 'sqlite',
    'sh', 'bat', 'ps1', 'cmd',
    'exe', 'msi', 'apk', 'dmg', 'iso',
    'ttf', 'otf', 'woff', 'woff2',
  };

  bool get _looksLikeFile {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return false;
    final ext = name.substring(dot + 1).toLowerCase();
    return _knownFileExtensions.contains(ext);
  }

  String get sizeHuman {
    if (size <= 0) return '';
    if (size < 1024) return '$size o';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} Ko';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} Mo';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(2)} Go';
  }

  String get iconEmoji {
    // Garde-fou : si le type indique 'folder' mais que le nom a une
    // extension de fichier connue ET qu'aucun enfant n'est attendu
    // pour un dossier (ce champ n'existe pas ici, donc on se base
    // uniquement sur l'extension), on traite quand même comme un
    // fichier pour l'affichage — protège contre un cache corrompu
    // où `type` a été mal sérialisé.
    if (isFolder && !_looksLikeFile) return '📁';
    final ext = (extension ?? '').toLowerCase();
    const icons = {
      // Documents
      'pdf': '📄',
      'doc': '📝', 'docx': '📝', 'odt': '📝', 'rtf': '📝',
      'xls': '📊', 'xlsx': '📊', 'csv': '📊', 'ods': '📊',
      'ppt': '📑', 'pptx': '📑', 'odp': '📑', 'key': '📑',
      'txt': '📃', 'md': '📃', 'log': '📃',
      // Images
      'jpg': '🖼', 'jpeg': '🖼', 'png': '🖼', 'gif': '🖼',
      'webp': '🖼', 'bmp': '🖼', 'heic': '🖼', 'svg': '🖼',
      'ico': '🖼', 'tiff': '🖼', 'tif': '🖼',
      // Audio / vidéo
      'mp4': '🎬', 'mkv': '🎬', 'avi': '🎬', 'mov': '🎬',
      'wmv': '🎬', 'flv': '🎬', 'webm': '🎬',
      'mp3': '🎵', 'wav': '🎵', 'ogg': '🎵', 'flac': '🎵',
      'aac': '🎵', 'm4a': '🎵',
      // Archives
      'zip': '🗜', 'rar': '🗜', '7z': '🗜', 'tar': '🗜',
      'gz': '🗜', 'bz2': '🗜', 'xz': '🗜',
      // Code / config / data
      'json': '🧩', 'xml': '🧩', 'yaml': '🧩', 'yml': '🧩',
      'ini': '⚙️', 'conf': '⚙️', 'cfg': '⚙️', 'env': '⚙️',
      'php': '🐘', 'py': '🐍', 'java': '☕', 'jar': '☕',
      'js': '📜', 'ts': '📜', 'dart': '📜', 'kt': '📜',
      'c': '💻', 'cpp': '💻', 'h': '💻', 'cs': '💻',
      'html': '🌐', 'htm': '🌐', 'css': '🎨',
      'sql': '🗄', 'db': '🗄', 'sqlite': '🗄',
      'sh': '🖥', 'bat': '🖥', 'ps1': '🖥', 'cmd': '🖥',
      'exe': '⚙️', 'msi': '⚙️', 'apk': '📱', 'dmg': '💿', 'iso': '💿',
      // Polices
      'ttf': '🔤', 'otf': '🔤', 'woff': '🔤', 'woff2': '🔤',
    };
    return icons[ext] ?? '🗂️';
  }

  String get fileCategory {
    if (isFolder) return 'folder';
    final ext = (extension ?? '').toLowerCase();
    if (ext == 'pdf') return 'pdf';
    if ({'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic'}.contains(ext)) {
      return 'image';
    }
    if ({'mp4', 'mkv', 'avi', 'mov'}.contains(ext)) return 'video';
    if ({'mp3', 'wav', 'ogg', 'flac'}.contains(ext)) return 'audio';
    if ({'doc', 'docx'}.contains(ext)) return 'doc';
    if ({'xls', 'xlsx', 'csv'}.contains(ext)) return 'spreadsheet';
    if ({'zip', 'rar', '7z', 'tar', 'gz'}.contains(ext)) return 'archive';
    return 'default';
  }

  factory BoxItem.fromJson(Map<String, dynamic> json) {
    final name = json['name'] as String? ?? '';
    final ext = name.contains('.') ? name.split('.').last : null;
    return BoxItem(
      id: json['id'] as String? ?? '',
      name: name,
      type: json['type'] as String? ?? 'file',
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedAt: json['modified_at'] as String?,
      createdAt: json['created_at'] as String?,
      extension: ext,
      sha1: json['sha1'] as String?,
    );
  }

  BoxItem copyWith({
    String? id,
    String? name,
    String? type,
    int? size,
    String? modifiedAt,
    String? extension,
    bool clearExtension = false,
    String? sha1,
    String? encryptedBoxName,
  }) {
    return BoxItem(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      size: size ?? this.size,
      modifiedAt: modifiedAt ?? this.modifiedAt,
      extension: clearExtension ? null : (extension ?? this.extension),
      sha1: sha1 ?? this.sha1,
      encryptedBoxName: encryptedBoxName ?? this.encryptedBoxName,
    );
  }
}

class BoxUser {
  final String id;
  final String name;
  final String login;
  final int spaceUsed;
  final int spaceAmount;

  const BoxUser({
    required this.id,
    required this.name,
    required this.login,
    this.spaceUsed = 0,
    this.spaceAmount = 0,
  });

  factory BoxUser.fromJson(Map<String, dynamic> json) {
    return BoxUser(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      login: json['login'] as String? ?? '',
      spaceUsed: (json['space_used'] as num?)?.toInt() ?? 0,
      spaceAmount: (json['space_amount'] as num?)?.toInt() ?? 0,
    );
  }
}

class FolderEntry {
  final String id;
  final String name;

  const FolderEntry(this.id, this.name);
}

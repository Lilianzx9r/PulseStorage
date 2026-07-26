// lib/models/connection.dart

class BoxConnection {
  final String name;
  final String localFolder;
  final String localFolder2;
  final String clientIdEnc;
  final String clientSecretEnc;
  final String description;
  final String boxUserId;
  final String boxLogin;

  /// ID du dossier Box lié au dossier local principal (localFolder),
  /// utilisé comme ancre de résolution du chemin partagé dans la vue
  /// double panneau. Vide = non lié (résolution depuis la racine Box).
  final String boxLinkFolder1;

  /// Idem pour le dossier local secondaire (localFolder2).
  final String boxLinkFolder2;

  const BoxConnection({
    required this.name,
    this.localFolder = '',
    this.localFolder2 = '',
    this.clientIdEnc = '',
    this.clientSecretEnc = '',
    this.description = '',
    this.boxUserId = '',
    this.boxLogin = '',
    this.boxLinkFolder1 = '',
    this.boxLinkFolder2 = '',
  });

  BoxConnection copyWith({
    String? name,
    String? localFolder,
    String? localFolder2,
    String? clientIdEnc,
    String? clientSecretEnc,
    String? description,
    String? boxUserId,
    String? boxLogin,
    String? boxLinkFolder1,
    String? boxLinkFolder2,
  }) {
    return BoxConnection(
      name: name ?? this.name,
      localFolder: localFolder ?? this.localFolder,
      localFolder2: localFolder2 ?? this.localFolder2,
      clientIdEnc: clientIdEnc ?? this.clientIdEnc,
      clientSecretEnc: clientSecretEnc ?? this.clientSecretEnc,
      description: description ?? this.description,
      boxUserId: boxUserId ?? this.boxUserId,
      boxLogin: boxLogin ?? this.boxLogin,
      boxLinkFolder1: boxLinkFolder1 ?? this.boxLinkFolder1,
      boxLinkFolder2: boxLinkFolder2 ?? this.boxLinkFolder2,
    );
  }

  Map<String, dynamic> toMap() => {
    'name': name,
    'local_folder': localFolder,
    'local_folder2': localFolder2,
    'client_id_enc': clientIdEnc,
    'client_secret_enc': clientSecretEnc,
    'description': description,
    'box_user_id': boxUserId,
    'box_login': boxLogin,
    'box_link_folder1': boxLinkFolder1,
    'box_link_folder2': boxLinkFolder2,
  };

  factory BoxConnection.fromMap(Map<String, dynamic> m) => BoxConnection(
    name: m['name'] as String? ?? '',
    localFolder: m['local_folder'] as String? ?? '',
    localFolder2: m['local_folder2'] as String? ?? '',
    clientIdEnc: m['client_id_enc'] as String? ?? '',
    clientSecretEnc: m['client_secret_enc'] as String? ?? '',
    description: m['description'] as String? ?? '',
    boxUserId: m['box_user_id'] as String? ?? '',
    boxLogin: m['box_login'] as String? ?? '',
    boxLinkFolder1: m['box_link_folder1'] as String? ?? '',
    boxLinkFolder2: m['box_link_folder2'] as String? ?? '',
  );
}

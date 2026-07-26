// lib/models/token_data.dart

class TokenData {
  final String accessToken;
  final String refreshToken;
  final double expiresAt; // Unix timestamp

  const TokenData({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  bool get isExpired {
    const bufferSeconds = 300;
    return DateTime.now().millisecondsSinceEpoch / 1000 >=
        expiresAt - bufferSeconds;
  }

  Map<String, dynamic> toJson() => {
    'access_token': accessToken,
    'refresh_token': refreshToken,
    'expires_at': expiresAt,
  };

  factory TokenData.fromJson(Map<String, dynamic> json) => TokenData(
    accessToken: json['access_token'] as String,
    refreshToken: json['refresh_token'] as String,
    expiresAt: (json['expires_at'] as num).toDouble(),
  );
}

class BoxUserInfo {
  final String id;
  final String name;
  final String login;

  const BoxUserInfo({
    required this.id,
    required this.name,
    required this.login,
  });

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'login': login};

  factory BoxUserInfo.fromJson(Map<String, dynamic> json) => BoxUserInfo(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    login: json['login'] as String? ?? '',
  );
}

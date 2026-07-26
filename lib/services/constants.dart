// lib/services/constants.dart
class BoxConstants {
  // ── Credentials par défaut (remplacer par les vôtres) ────
  static const String clientId     = 'VOTRE_CLIENT_ID';
  static const String clientSecret = 'VOTRE_CLIENT_SECRET';

  // ── Port OAuth fixe — DOIT correspondre au redirect_uri ──
  // enregistré dans Box Developer Console :
  //   http://localhost:8719/callback
  static const int    oauthPort    = 8080;
  static const String redirectUri  = 'http://localhost:$oauthPort/callback';

  // ── Endpoints Box ─────────────────────────────────────────
  static const String authUrl   = 'https://account.box.com/api/oauth2/authorize';
  static const String tokenUrl  = 'https://api.box.com/oauth2/token';
  static const String revokeUrl = 'https://api.box.com/oauth2/revoke';
  static const String apiBase   = 'https://api.box.com/2.0';
  static const String uploadUrl = 'https://upload.box.com';

  static const String rootFolderId = '0';

  // ── Clé d'obfuscation XOR (identique à BeeWare) ──────────
  static const List<int> obfKey = [
    0x4B, 0x72, 0x21, 0x9F, 0x3C, 0xA8, 0x55, 0xD1,
    0x08, 0xEE, 0x7A, 0x2B, 0xC4, 0x91, 0x6D, 0x44,
    0xB9, 0x37, 0xF0, 0x5E, 0x19, 0xCC, 0x83, 0x2A,
    0x76, 0xDB, 0x4F, 0x11, 0xE3, 0x68, 0xAA, 0x9C,
  ];
}

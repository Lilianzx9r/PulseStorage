// lib/services/auth_service.dart
//
// OAuth2 via navigateur externe + serveur HTTP local.
// Fonctionne sur toutes les plateformes : Windows, Android, iOS, macOS, Linux.
// L'app affiche un dialog d'attente pendant que l'utilisateur se connecte
// dans le navigateur, puis reprend automatiquement dès le callback reçu.
//
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/token_data.dart';
import 'auth_exceptions.dart';
import 'constants.dart';
import 'token_service.dart';

class AuthService {
  final TokenService _tokenService;
  final Dio          _dio;

  String? activeClientId;
  String? activeClientSecret;
  String? activeClientName;

  AuthService({required TokenService tokenService, required Dio dio})
      : _tokenService = tokenService,
        _dio          = dio;

  // ── OAuth2 : navigateur externe + serveur HTTP local ──────

  Future<BoxUserInfo> launchOAuth({
    required String clientId,
    required String clientSecret,
    String? loginHint,
  }) async {
    activeClientId     = clientId;
    activeClientSecret = clientSecret;

    const port        = BoxConstants.oauthPort;
    final redirectUri = 'http://localhost:$port/callback';

    // URL identique à BeeWare get_auth_url()
    final encodedRedirect = Uri.encodeComponent(redirectUri);
    final authUrl =
        '${BoxConstants.authUrl}'
        '?response_type=code'
        '&client_id=$clientId'
        '&redirect_uri=$encodedRedirect';

    // 1. Démarrer le serveur AVANT d'ouvrir le navigateur
    final completer = Completer<String>();
    final server    = await _bindServer(port);

    // 2. Timeout 5 minutes
    final timeout = Timer(const Duration(minutes: 5), () {
      if (!completer.isCompleted) {
        completer.completeError(
          Exception('Délai d\'authentification expiré (5 minutes).'),
        );
        server.close(force: true);
      }
    });

    // 3. Écouter le callback Box
    server.listen((req) async {
      if (req.requestedUri.path != '/callback') {
        req.response
          ..statusCode = 404
          ..close();
        return;
      }

      final code      = req.requestedUri.queryParameters['code'];
      final error     = req.requestedUri.queryParameters['error'];
      final errorDesc = req.requestedUri.queryParameters['error_description'] ?? '';

      // Page HTML de confirmation dans le navigateur
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write(error != null
            ? _htmlPage('❌ Erreur', 'Authentification échouée : $error — $errorDesc')
            : _htmlPage('✅ Connecté !', 'Revenez dans PulseStorage.'));
      await req.response.close();
      await server.close(force: true);
      timeout.cancel();

      if (error != null) {
        completer.completeError(Exception('Box OAuth: $error — $errorDesc'));
      } else if (code != null && code.isNotEmpty) {
        completer.complete(code);
      } else {
        completer.completeError(Exception('Code OAuth absent.'));
      }
    });

    // 4. Ouvrir le navigateur
    final launched = await launchUrl(
      Uri.parse(authUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      await server.close(force: true);
      timeout.cancel();
      throw Exception('Impossible d\'ouvrir le navigateur système.');
    }

    // 5. Attendre le code (l'UI affiche un dialog pendant ce temps)
    final code = await completer.future;

    // 6. Échanger le code contre les tokens
    return _exchangeCode(
      code:         code,
      clientId:     clientId,
      clientSecret: clientSecret,
      redirectUri:  redirectUri,
    );
  }

  // ── Bind serveur avec gestion port occupé ─────────────────

  Future<HttpServer> _bindServer(int port) async {
    try {
      return await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        port,
        shared: false,
      );
    } on SocketException {
      throw Exception(
        'Le port $port est déjà utilisé.\n'
        'Fermez les autres instances de PulseStorage et réessayez.',
      );
    }
  }

  // ── Échange code → tokens ─────────────────────────────────

  Future<BoxUserInfo> _exchangeCode({
    required String code,
    required String clientId,
    required String clientSecret,
    required String redirectUri,
  }) async {
    final resp = await _dio.post(
      BoxConstants.tokenUrl,
      data: {
        'grant_type':    'authorization_code',
        'code':          code,
        'client_id':     clientId,
        'client_secret': clientSecret,
        'redirect_uri':  redirectUri,
      },
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );

    final data = resp.data as Map<String, dynamic>;
    if (data.containsKey('error')) {
      throw Exception(
        'Box token error: ${data['error']} — ${data['error_description'] ?? ''}',
      );
    }

    final tokenData = TokenData(
      accessToken:  data['access_token']  as String,
      refreshToken: data['refresh_token'] as String,
      expiresAt: DateTime.now().millisecondsSinceEpoch / 1000 +
          (data['expires_in'] as num).toDouble(),
    );
    await _tokenService.saveTokens(tokenData);

    if (activeClientName != null) {
      await _tokenService.saveClientInfo({
        'display_name':  activeClientName!,
        'client_id':     activeClientId     ?? '',
        'client_secret': activeClientSecret ?? '',
      });
    }

    final user = await _fetchCurrentUser(tokenData.accessToken);
    await _tokenService.saveUserInfo(user);
    return user;
  }

  // ── Refresh token ─────────────────────────────────────────

  Future<String> ensureValidToken() async {
    final tokens = await _tokenService.loadTokens();
    if (tokens == null) {
      throw const SessionExpiredException('Aucun token enregistré.');
    }
    if (!tokens.isExpired) return tokens.accessToken;

    final clientInfo   = await _tokenService.loadClientInfo();
    final clientId     = activeClientId     ?? clientInfo?['client_id']     ?? BoxConstants.clientId;
    final clientSecret = activeClientSecret ?? clientInfo?['client_secret'] ?? BoxConstants.clientSecret;

    Map<String, dynamic> data;
    try {
      final resp = await _dio.post(
        BoxConstants.tokenUrl,
        data: {
          'grant_type':    'refresh_token',
          'refresh_token': tokens.refreshToken,
          'client_id':     clientId,
          'client_secret': clientSecret,
        },
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      data = resp.data as Map<String, dynamic>;
    } on DioException catch (e) {
      // 400/401 avec invalid_grant = refresh_token mort → session expirée
      final body = e.response?.data;
      final errCode = (body is Map) ? body['error'] as String? : null;
      if (e.response?.statusCode == 400 ||
          e.response?.statusCode == 401 ||
          errCode == 'invalid_grant') {
        await _tokenService.clearTokens();
        throw SessionExpiredException(
          'Le refresh token a été refusé par Box (${errCode ?? e.response?.statusCode}).',
        );
      }
      rethrow; // erreur réseau temporaire → ne pas déconnecter
    }

    if (data.containsKey('error')) {
      final errCode = data['error'] as String?;
      if (errCode == 'invalid_grant') {
        await _tokenService.clearTokens();
        throw SessionExpiredException('Refresh token invalide ou révoqué.');
      }
      throw Exception('Refresh error: $errCode');
    }

    final newTokens = TokenData(
      accessToken:  data['access_token']  as String,
      refreshToken: data['refresh_token'] as String,
      expiresAt: DateTime.now().millisecondsSinceEpoch / 1000 +
          (data['expires_in'] as num).toDouble(),
    );
    await _tokenService.saveTokens(newTokens);
    return newTokens.accessToken;
  }

  // ── Déconnexion ───────────────────────────────────────────

  Future<void> logout() async {
    final tokens = await _tokenService.loadTokens();
    if (tokens != null) {
      try {
        final clientInfo   = await _tokenService.loadClientInfo();
        final clientId     = activeClientId     ?? clientInfo?['client_id']     ?? BoxConstants.clientId;
        final clientSecret = activeClientSecret ?? clientInfo?['client_secret'] ?? BoxConstants.clientSecret;
        await _dio.post(
          BoxConstants.revokeUrl,
          data: {
            'client_id':     clientId,
            'client_secret': clientSecret,
            'token':         tokens.accessToken,
          },
          options: Options(contentType: Headers.formUrlEncodedContentType),
        );
      } catch (_) {}
    }
    await _tokenService.clearTokens();
    activeClientId     = null;
    activeClientSecret = null;
    activeClientName   = null;
  }

  // ── Helpers ───────────────────────────────────────────────

  Future<BoxUserInfo> _fetchCurrentUser(String accessToken) async {
    final resp = await _dio.get(
      '${BoxConstants.apiBase}/users/me',
      options: Options(headers: {'Authorization': 'Bearer $accessToken'}),
    );
    return BoxUserInfo.fromJson(resp.data as Map<String, dynamic>);
  }

  String _htmlPage(String title, String message) => '''
<!DOCTYPE html><html lang="fr"><head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>$title — PulseStorage</title>
  <style>
    *{box-sizing:border-box;margin:0;padding:0}
    body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;
         background:#f0f4ff;display:flex;justify-content:center;
         align-items:center;min-height:100vh}
    .card{background:#fff;padding:48px 40px;border-radius:20px;
          text-align:center;box-shadow:0 8px 32px rgba(0,60,200,.12);
          max-width:420px;width:90%}
    h2{color:#0061D5;font-size:22px;margin-bottom:12px}
    p{color:#555;font-size:14px;line-height:1.6}
    .bar{width:100%;height:4px;background:#e8edf8;border-radius:2px;
         margin-top:24px;overflow:hidden}
    .bar-fill{height:100%;width:0;background:#0061D5;border-radius:2px;
              animation:fill 2s linear forwards}
    @keyframes fill{to{width:100%}}
  </style>
</head><body>
  <div class="card">
    <h2>$title</h2><p>$message</p>
    <div class="bar"><div class="bar-fill"></div></div>
  </div>
  <script>setTimeout(()=>window.close(),2500)</script>
</body></html>''';
}

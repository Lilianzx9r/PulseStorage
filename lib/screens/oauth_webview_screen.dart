// lib/screens/oauth_webview_screen.dart
//
// Browser intégré pour le flux OAuth2 Box.
// Intercepte la navigation vers http://localhost:8080/callback?code=...
// directement dans la WebView sans démarrer de serveur HTTP local.
//
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

class OAuthWebViewScreen extends StatefulWidget {
  final String authUrl;
  final String redirectUri; // ex: http://localhost:8080/callback

  const OAuthWebViewScreen({
    super.key,
    required this.authUrl,
    required this.redirectUri,
  });

  @override
  State<OAuthWebViewScreen> createState() => _OAuthWebViewScreenState();
}

class _OAuthWebViewScreenState extends State<OAuthWebViewScreen> {
  late final WebViewController _controller;
  bool _loading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _initWebView();
  }

  void _initWebView() {
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(
        'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 '
        'Chrome/120.0.0.0 Mobile Safari/537.36 PulseStorage/1.0',
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (error) {
            // Ignorer les erreurs sur localhost:8080 — c'est le callback intercepté
            if (error.url?.contains('localhost') == true) return;
            if (mounted) {
              setState(() {
                _loading      = false;
                _errorMessage = 'Erreur réseau : ${error.description}';
              });
            }
          },
          onNavigationRequest: (request) {
            final url = request.url;
            // Intercepter le redirect Box vers notre redirect_uri
            if (url.startsWith(widget.redirectUri)) {
              final uri   = Uri.parse(url);
              final code  = uri.queryParameters['code'];
              final error = uri.queryParameters['error'];
              final errorDesc = uri.queryParameters['error_description'] ?? '';

              if (error != null) {
                Navigator.of(context).pop(
                  OAuthResult.error('Box OAuth error: $error — $errorDesc'),
                );
              } else if (code != null && code.isNotEmpty) {
                Navigator.of(context).pop(OAuthResult.success(code));
              } else {
                Navigator.of(context).pop(
                  OAuthResult.error('Code OAuth absent dans le callback.'),
                );
              }
              // Bloquer la navigation vers localhost (n'existe pas vraiment)
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.authUrl));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: const Color(0xFF0061D5),
        foregroundColor: Colors.white,
        title: Row(
          children: [
            const Text('🔒', style: TextStyle(fontSize: 16)),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Connexion Box',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(
            OAuthResult.error('Authentification annulée par l\'utilisateur.'),
          ),
        ),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(
                  backgroundColor: Color(0xFF0039A6),
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                  minHeight: 3,
                ),
              )
            : null,
      ),
      body: _errorMessage != null
          ? _ErrorView(
              message:   _errorMessage!,
              onRetry:   () {
                setState(() {
                  _errorMessage = null;
                  _loading      = true;
                });
                _controller.loadRequest(Uri.parse(widget.authUrl));
              },
              onCancel: () => Navigator.of(context).pop(
                OAuthResult.error(_errorMessage!),
              ),
            )
          : WebViewWidget(controller: _controller),
    );
  }
}

// ── Résultat OAuth ────────────────────────────────────────

class OAuthResult {
  final String? code;
  final String? errorMessage;

  const OAuthResult._({this.code, this.errorMessage});

  factory OAuthResult.success(String code) => OAuthResult._(code: code);
  factory OAuthResult.error(String msg)    => OAuthResult._(errorMessage: msg);

  bool get isSuccess => code != null;
}

// ── Vue d'erreur ──────────────────────────────────────────

class _ErrorView extends StatelessWidget {
  final String       message;
  final VoidCallback onRetry;
  final VoidCallback onCancel;

  const _ErrorView({
    required this.message,
    required this.onRetry,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('🌐', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 16),
            const Text(
              'Connexion impossible',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey[600], fontSize: 13),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: onCancel,
                  child: const Text('Annuler'),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: onRetry,
                  icon:  const Icon(Icons.refresh),
                  label: const Text('Réessayer'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0061D5),
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

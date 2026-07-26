// lib/services/auth_exceptions.dart
//
// Exception levée lorsque la session Box est définitivement invalide
// (refresh_token expiré/révoqué). Permet de distinguer ce cas d'une
// simple erreur réseau et de forcer le retour à LoginScreen.

class SessionExpiredException implements Exception {
  final String reason;
  const SessionExpiredException([this.reason = 'Session expirée']);

  @override
  String toString() => 'SessionExpiredException: $reason';
}

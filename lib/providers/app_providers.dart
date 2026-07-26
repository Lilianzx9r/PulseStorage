// lib/providers/app_providers.dart
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/box_item.dart';
import '../services/auth_service.dart';
import '../services/box_repository.dart';
import '../services/connections_db.dart';
import '../services/crypto_repository.dart';
import '../services/crypto_service.dart';
import '../services/token_service.dart';

// ── Services de base ─────────────────────────────────────

final tokenServiceProvider = Provider<TokenService>((_) => TokenService());

final dioProvider = Provider<Dio>((ref) {
  return Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 30),
    receiveTimeout: const Duration(seconds: 120),
    sendTimeout:    const Duration(seconds: 120),
  ));
});

final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(
    tokenService: ref.read(tokenServiceProvider),
    dio:          ref.read(dioProvider),
  );
});

final cryptoServiceProvider = Provider<CryptoService>((_) => CryptoService());

final boxRepositoryProvider = Provider<BoxRepository>((ref) {
  return BoxRepository(
    dio:  ref.read(dioProvider),
    auth: ref.read(authServiceProvider),
  );
});

final cryptoRepositoryProvider = Provider<CryptoRepository>((ref) {
  return CryptoRepository(
    base:   ref.read(boxRepositoryProvider),
    crypto: ref.read(cryptoServiceProvider),
  );
});

final connectionsDbProvider = Provider<ConnectionsDB>((_) => ConnectionsDB());

// ── Sentinelle pour distinguer "pas d'erreur" de "erreur vide" ───

const _noError = Object();

// ── State: auth ───────────────────────────────────────────

class AuthState {
  final bool    isLoggedIn;
  final bool    isLoading;
  final String? error;
  final String? userLogin;
  final String? userLabel;

  const AuthState({
    this.isLoggedIn = false,
    this.isLoading  = false,
    this.error,
    this.userLogin,
    this.userLabel,
  });

  // clearError: si true, force error à null même si aucun error n'est passé
  AuthState copyWith({
    bool?   isLoggedIn,
    bool?   isLoading,
    Object? error = _noError,   // sentinelle — _noError = "ne pas changer"
    String? userLogin,
    String? userLabel,
  }) {
    return AuthState(
      isLoggedIn: isLoggedIn ?? this.isLoggedIn,
      isLoading:  isLoading  ?? this.isLoading,
      error:      identical(error, _noError)
                    ? this.error
                    : error as String?,
      userLogin:  userLogin  ?? this.userLogin,
      userLabel:  userLabel  ?? this.userLabel,
    );
  }
}

class AuthNotifier extends StateNotifier<AuthState> {
  final AuthService  _auth;
  final TokenService _tokens;

  AuthNotifier(this._auth, this._tokens) : super(const AuthState()) {
    _checkInitialState();
  }

  Future<void> _checkInitialState() async {
    try {
      final loggedIn = await _tokens.isLoggedIn();
      if (loggedIn) {
        final user = await _tokens.loadUserInfo();
        state = AuthState(
          isLoggedIn: true,
          userLogin:  user?.login,
          userLabel:  user?.login,
        );
      }
    } catch (_) {
      // Si erreur lors de la vérif initiale, on reste déconnecté
      state = const AuthState();
    }
  }

  Future<void> loginWithClient({
    required String clientId,
    required String clientSecret,
    required String clientName,
    String? loginHint,
  }) async {
    // Passer en mode chargement, effacer l'erreur précédente
    state = state.copyWith(isLoading: true, error: null);

    try {
      _auth.activeClientId     = clientId;
      _auth.activeClientSecret = clientSecret;
      _auth.activeClientName   = clientName;

      final user = await _auth.launchOAuth(
        loginHint:    loginHint,
        clientId:     clientId,
        clientSecret: clientSecret,
      );

      // Succès
      state = AuthState(
        isLoggedIn: true,
        userLogin:  user.login,
        userLabel:  user.login,
      );
    } catch (e) {
      // IMPORTANT : isLoading = false pour débloquer l'UI
      state = AuthState(
        isLoggedIn: false,
        isLoading:  false,
        error:      _friendlyError(e),
      );
    }
  }

  /// Remet l'état à l'identique d'un état non-chargé sans erreur.
  /// Appelé depuis LoginScreen si l'utilisateur veut réessayer.
  void resetError() {
    state = state.copyWith(isLoading: false, error: null);
  }

  Future<void> logout() async {
    await _auth.logout();
    state = const AuthState();
  }

  /// Transforme une exception technique en message lisible.
  String _friendlyError(Object e) {
    final msg = e.toString();
    if (msg.contains('invalid_client'))
      return '❌ Client ID ou Secret invalide.\nVérifiez vos credentials Box.';
    if (msg.contains('invalid_grant'))
      return '❌ Code d\'autorisation expiré. Veuillez réessayer.';
    if (msg.contains('port'))
      return '❌ Port 8719 déjà utilisé.\nFermez les autres instances de PulseStorage.';
    if (msg.contains('navigateur') || msg.contains('browser'))
      return '❌ Impossible d\'ouvrir le navigateur.';
    if (msg.contains('annul') || msg.contains('cancel'))
      return '⚠️ Authentification annulée.';
    if (msg.contains('expiré') || msg.contains('timeout'))
      return '⚠️ Délai dépassé. Veuillez réessayer.';
    if (msg.contains('CSRF') || msg.contains('state'))
      return '❌ Erreur de sécurité OAuth (state mismatch).';
    return '❌ Erreur : $msg';
  }
}

final authNotifierProvider =
    StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(
    ref.read(authServiceProvider),
    ref.read(tokenServiceProvider),
  );
});

// ── State: navigateur de fichiers ─────────────────────────

class FileBrowserState {
  final List<FolderEntry> folderStack;
  final List<BoxItem>     items;
  final bool              isLoading;
  final String?           statusMessage;
  final bool              statusIsError;
  final Map<String, double> fileProgress;

  const FileBrowserState({
    this.folderStack  = const [FolderEntry('0', 'Mes fichiers')],
    this.items        = const [],
    this.isLoading    = false,
    this.statusMessage,
    this.statusIsError = false,
    this.fileProgress  = const {},
  });

  FolderEntry get currentFolder => folderStack.last;
  bool get canGoBack => folderStack.length > 1;

  FileBrowserState copyWith({
    List<FolderEntry>?    folderStack,
    List<BoxItem>?        items,
    bool?                 isLoading,
    String?               statusMessage,
    bool                  clearStatus   = false,
    bool?                 statusIsError,
    Map<String, double>?  fileProgress,
  }) {
    return FileBrowserState(
      folderStack:   folderStack   ?? this.folderStack,
      items:         items         ?? this.items,
      isLoading:     isLoading     ?? this.isLoading,
      statusMessage: clearStatus ? null : (statusMessage ?? this.statusMessage),
      statusIsError: statusIsError ?? this.statusIsError,
      fileProgress:  fileProgress  ?? this.fileProgress,
    );
  }
}

class FileBrowserNotifier extends StateNotifier<FileBrowserState> {
  final CryptoRepository _crypto;
  final BoxRepository    _box;

  FileBrowserNotifier(this._crypto, this._box) : super(const FileBrowserState());

  Future<void> loadCurrentFolder() async {
    state = state.copyWith(isLoading: true, clearStatus: true);
    try {
      final items  = await _crypto.getFolderItemsDecrypted(state.currentFolder.id);
      final sorted = _sortItems(items);
      state = state.copyWith(isLoading: false, items: sorted);
    } catch (e) {
      state = state.copyWith(
        isLoading:     false,
        statusMessage: '❌ Erreur : $e',
        statusIsError: true,
      );
    }
  }

  List<BoxItem> _sortItems(List<BoxItem> items) {
    final folders = items.where((i) => i.isFolder).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final files = items.where((i) => i.isFile).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return [...folders, ...files];
  }

  void openFolder(BoxItem item) {
    state = state.copyWith(
      folderStack: [...state.folderStack, FolderEntry(item.id, item.name)],
    );
    loadCurrentFolder();
  }

  void goBack() {
    if (!state.canGoBack) return;
    state = state.copyWith(
      folderStack: state.folderStack.sublist(0, state.folderStack.length - 1),
    );
    loadCurrentFolder();
  }

  void refresh() => loadCurrentFolder();

  Future<void> deleteItem(BoxItem item) async {
    try {
      if (item.isFolder) {
        await _box.deleteFolder(item.id);
      } else {
        await _box.deleteFile(item.id);
      }
      await loadCurrentFolder();
    } catch (e) {
      state = state.copyWith(
        statusMessage: '❌ Suppression échouée : $e',
        statusIsError: true,
      );
    }
  }

  Future<void> createFolder(String name) async {
    try {
      await _box.createFolder(name, state.currentFolder.id);
      await loadCurrentFolder();
    } catch (e) {
      state = state.copyWith(
        statusMessage: '❌ Création échouée : $e',
        statusIsError: true,
      );
    }
  }

  Future<void> createEncryptedFolder(String name) async {
    try {
      await _crypto.createEncryptedFolder(name, state.currentFolder.id);
      await loadCurrentFolder();
    } catch (e) {
      state = state.copyWith(
        statusMessage: '❌ Création chiffrée échouée : $e',
        statusIsError: true,
      );
    }
  }

  Future<void> renameItem(BoxItem item, String newName) async {
    try {
      await _box.renameItem(item, newName);
      await loadCurrentFolder();
    } catch (e) {
      state = state.copyWith(
        statusMessage: '❌ Renommage échoué : $e',
        statusIsError: true,
      );
    }
  }

  void setStatus(String msg, {bool isError = false}) {
    state = state.copyWith(statusMessage: msg, statusIsError: isError);
  }

  void clearStatus() => state = state.copyWith(clearStatus: true);
  void reset()        => state = const FileBrowserState();
}

final fileBrowserProvider =
    StateNotifierProvider<FileBrowserNotifier, FileBrowserState>((ref) {
  return FileBrowserNotifier(
    ref.read(cryptoRepositoryProvider),
    ref.read(boxRepositoryProvider),
  );
});

// Import pour tree_provider (évite les imports circulaires)
// Les providers de cache/sync/action sont dans tree_provider.dart

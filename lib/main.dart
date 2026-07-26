// lib/main.dart
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'providers/app_providers.dart';
import 'providers/tree_provider.dart';
import 'screens/explorer_screen.dart';
import 'screens/login_screen.dart';
import 'services/crypto_service.dart';
import 'services/token_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  final cryptoService = CryptoService();

  // Vérifier si la session précédente s'est terminée proprement.
  // Sur Windows, la fermeture via la croix ne déclenche pas toujours
  // didChangeAppLifecycleState → ce guard force la déconnexion.
  final tokenService = TokenService();
  await tokenService.checkAndMarkSession();

  runApp(
    ProviderScope(
      overrides: [
        cryptoServiceProvider.overrideWithValue(cryptoService),
      ],
      child: const PulseStorageApp(),
    ),
  );
}

class PulseStorageApp extends ConsumerWidget {
  const PulseStorageApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'PulseStorage',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0061D5),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0061D5),
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF0061D5),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        cardTheme: CardThemeData(
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      home: const _AppEntryPoint(),
    );
  }
}

class _AppEntryPoint extends ConsumerStatefulWidget {
  const _AppEntryPoint();

  @override
  ConsumerState<_AppEntryPoint> createState() => _AppEntryPointState();
}

class _AppEntryPointState extends ConsumerState<_AppEntryPoint>
    with WidgetsBindingObserver {

  bool    _checking       = true;
  String  _connectionName = '';
  String  _localFolder    = '';
  String  _localFolder2   = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // ── Cycle de vie de l'application ────────────────────────

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    // Sur toutes les plateformes : déconnecter proprement quand
    // l'app est fermée ou mise en arrière-plan de manière définitive.
    if (state == AppLifecycleState.detached) {
      _logout();
    }
    // Sur desktop Windows/macOS/Linux, "paused" = fenêtre fermée.
    // Sur mobile, "paused" = juste mis en arrière-plan → on attend
    // "detached" qui signifie fermeture réelle.
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      if (state == AppLifecycleState.paused) {
        _logout();
      }
    }
  }

  Future<void> _logout() async {
    try {
      final auth = ref.read(authNotifierProvider);
      if (!auth.isLoggedIn) return;

      // Sauvegarder le cache sur Box avant déconnexion
      try {
        await ref.read(cacheServiceProvider).forceSave();
      } catch (_) {}

      // Retirer le flag de session active AVANT de révoquer le token
      // pour éviter une double déconnexion au prochain démarrage.
      await ref.read(tokenServiceProvider).clearSessionFlag();

      // Déconnecter de Box (révocation du token)
      await ref.read(authNotifierProvider.notifier).logout();
      ref.read(treeProvider.notifier).reset();
    } catch (_) {
      // Ignorer les erreurs si les providers sont déjà disposés
    }
  }

  // ── Restauration de la session ────────────────────────────

  Future<void> _restore() async {
    final auth = ref.read(authNotifierProvider);
    if (!auth.isLoggedIn) {
      if (mounted) setState(() => _checking = false);
      return;
    }

    try {
      final tokenService = ref.read(tokenServiceProvider);
      final clientInfo   = await tokenService.loadClientInfo();
      final connName     = clientInfo?['display_name'] ?? '';

      if (connName.isNotEmpty) {
        final db   = ref.read(connectionsDbProvider);
        await db.initialize();
        final dbPw = await tokenService.loadDbPassword();
        if (dbPw != null && dbPw.isNotEmpty) {
          await db.unlock(dbPw);
        }
        final conn = await db.get(connName);
        _connectionName = connName;
        _localFolder    = conn?.localFolder  ?? '';
        _localFolder2   = conn?.localFolder2 ?? '';

        // Filet de sécurité : si la BDD n'a pas pu être déverrouillée
        // (aucun mot de passe mémorisé) ou si la connexion n'y est
        // pas encore enregistrée (connexions "builtin"), reprendre les
        // dossiers depuis le stockage léger indépendant.
        if (_localFolder.isEmpty && _localFolder2.isEmpty) {
          final (f1, f2) = await tokenService.loadLocalFolders(connName);
          _localFolder  = f1;
          _localFolder2 = f2;
        }
      }
    } catch (_) {}

    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authNotifierProvider);

    if (!auth.isLoggedIn) return const LoginScreen();

    if (_checking) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return ExplorerScreen(
      connectionName: _connectionName,
      localFolder:    _localFolder,
      localFolder2:   _localFolder2,
    );
  }
}

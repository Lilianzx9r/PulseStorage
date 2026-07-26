import 'dart:async';
import 'dart:io';
// lib/screens/login_screen.dart
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/connection.dart';
import '../providers/app_providers.dart';
import '../services/connections_db.dart';
import '../services/obfuscation.dart';
import 'explorer_screen.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  late final ConnectionsDB _db;
  List<Map<String, String>> _clients = [];
  bool _dbUnlocked  = false;
  bool _dbLoading   = true;
  String? _connectingName;

  static const _boxBlue = Color(0xFF0061D5);

  @override
  void initState() {
    super.initState();
    _db = ref.read(connectionsDbProvider);
    _initDb();
  }

  Future<void> _initDb() async {
    await _db.initialize();
    final savedPw = await ref.read(tokenServiceProvider).loadDbPassword();
    if (savedPw != null && savedPw.isNotEmpty) {
      final ok = await _db.unlock(savedPw);
      if (ok) {
        _dbUnlocked = true;
        await _loadAllClients();
      }
    } else {
      _loadBuiltinClients();
    }
    if (mounted) setState(() => _dbLoading = false);
  }

  void _loadBuiltinClients() {
    _clients = [
      {
        'name':            'media00@laposte.net',
        'label':           'Compte 1',
        'clientIdEnc':     'fAcW_FjdYag5hAwapeUFLsBZhCxxpeBSR-8oZtYAnq4',
        'clientSecretEnc': 'KRtDr2XuG7Bpghd48qEdcc17wmlgm_sYPogGXq4-m-Y',
      },
      {
        'name':            'media01@laposte.net',
        'label':           'Compte 2',
        'clientIdEnc':     'KkcU80rQOqFimhYb9OFUMIxZxylqqrNBQes4eYQax_s',
        'clientSecretEnc': 'cx9w9HbBHIJqiQNlo6cgC9QGwRB7ndEZLoI2Y7oEnNI',
      },
    ];
  }

  Future<void> _loadAllClients() async {
    final conns = await _db.all();
    if (mounted) {
      setState(() {
        _clients = conns.map((c) => {
          'name':            c.name,
          'label':           c.description.isNotEmpty ? c.description : c.name,
          'clientIdEnc':     c.clientIdEnc,
          'clientSecretEnc': c.clientSecretEnc,
        }).toList();
      });
    }
  }

  // ── Déverrouillage BDD ────────────────────────────────────

  /// Affiche le dialog de mot de passe et déverrouille la base de
  /// connexions. Retourne `true` en cas de succès, `false` sinon
  /// (annulé ou mot de passe incorrect).
  Future<bool> _unlockDb() async {
    final pw = await _showPasswordDialog();
    if (pw == null || pw.isEmpty) return false;
    setState(() => _dbLoading = true);
    final ok = await _db.unlock(pw);
    setState(() => _dbLoading = false);
    if (ok) {
      _dbUnlocked = true;
      final save = await _showSavePasswordDialog();
      if (save == true) {
        await ref.read(tokenServiceProvider).saveDbPassword(pw);
      } else {
        await ref.read(tokenServiceProvider).clearDbPassword();
      }
      await _loadAllClients();
      return true;
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Mot de passe incorrect.')),
        );
      }
      return false;
    }
  }

  Future<String?> _showPasswordDialog() {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Déverrouiller les connexions'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Mot de passe',
            prefixIcon: Icon(Icons.lock),
          ),
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Déverrouiller'),
          ),
        ],
      ),
    );
  }

  Future<bool?> _showSavePasswordDialog() {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mémoriser ?'),
        content: const Text(
          'Mémoriser le mot de passe pour les prochains démarrages ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Non'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Oui'),
          ),
        ],
      ),
    );
  }

  // ── Connexion OAuth ───────────────────────────────────────

  Future<void> _connectClient(Map<String, String> client) async {
    if (ref.read(authNotifierProvider).isLoading) return;

    // Copier le nom d'utilisateur dans le presse-papier pour pouvoir
    // le coller directement dans la page de connexion Box qui s'ouvre.
    final userName = client['name'] ?? '';
    if (userName.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: userName));
    }

    final clientIdEnc     = client['clientIdEnc']     ?? '';
    final clientSecretEnc = client['clientSecretEnc'] ?? '';

    if (clientIdEnc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Déverrouillez la base de données pour accéder aux credentials.'),
        ),
      );
      return;
    }

    final clientId     = ObfuscationKey.deobfuscate(clientIdEnc);
    final clientSecret = ObfuscationKey.deobfuscate(clientSecretEnc);

    if (clientId.isEmpty || clientSecret.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Credentials invalides.')),
      );
      return;
    }

    // Afficher le dialog d'attente navigateur
    setState(() => _connectingName = client['name']);
    _showWaitingDialog(client['label'] ?? client['name'] ?? '');

    await ref.read(authNotifierProvider.notifier).loginWithClient(
      clientId:     clientId,
      clientSecret: clientSecret,
      clientName:   client['name'] ?? '',
      loginHint:    client['name'],
    );

    // Fermer le dialog d'attente s'il est encore ouvert
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }

    if (mounted) {
      setState(() => _connectingName = null);
      final authState = ref.read(authNotifierProvider);
      if (authState.isLoggedIn) {
        // Récupérer les dossiers locaux de la connexion : d'abord
        // depuis la BDD chiffrée si déverrouillée et connue, sinon
        // depuis le stockage léger indépendant (connexions builtin).
      final db      = ref.read(connectionsDbProvider);
      final conn    = await db.get(client['name'] ?? '');
      var localFolder  = conn?.localFolder  ?? '';
      var localFolder2 = conn?.localFolder2 ?? '';
      if (localFolder.isEmpty && localFolder2.isEmpty) {
        final tokenService = ref.read(tokenServiceProvider);
        final (f1, f2) = await tokenService.loadLocalFolders(client['name'] ?? '');
        localFolder  = f1;
        localFolder2 = f2;
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => ExplorerScreen(
            connectionName: client['name']  ?? '',
            localFolder:    localFolder,
            localFolder2:   localFolder2,
          )),
        );
      }
    }
  }

  /// Configure rapidement les deux dossiers locaux d'une connexion,
  /// sans nécessiter le déverrouillage de la base de connexions
  /// chiffrée — utile pour les connexions "builtin". Stocké dans le
  /// stockage léger indépendant (TokenService.saveLocalFolders).
  Future<void> _configureLocalFolders(String connectionName) async {
    final tokenService = ref.read(tokenServiceProvider);
    final (f1, f2) = await tokenService.loadLocalFolders(connectionName);
    var folder1 = f1;
    var folder2 = f2;

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('📁 Dossiers locaux'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  connectionName,
                  style: const TextStyle(
                    fontSize: 12, color: Color(0xFF0061D5), fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                const Text('Dossier principal', style: TextStyle(fontSize: 12)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        folder1.isEmpty ? '— non configuré —' : folder1,
                        style: TextStyle(
                          fontSize: 12,
                          color: folder1.isEmpty ? Colors.grey : Colors.black87,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon:  const Icon(Icons.folder_open, size: 18),
                      onPressed: () async {
                        final path = await FilePicker.platform.getDirectoryPath();
                        if (path != null) setDialogState(() => folder1 = path);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('Dossier secondaire', style: TextStyle(fontSize: 12)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        folder2.isEmpty ? '— non configuré —' : folder2,
                        style: TextStyle(
                          fontSize: 12,
                          color: folder2.isEmpty ? Colors.grey : Colors.black87,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon:  const Icon(Icons.folder_open, size: 18),
                      onPressed: () async {
                        final path = await FilePicker.platform.getDirectoryPath();
                        if (path != null) setDialogState(() => folder2 = path);
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () async {
                await tokenService.saveLocalFolders(
                  connectionName, folder1: folder1, folder2: folder2,
                );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Enregistrer'),
            ),
          ],
        ),
      ),
    );
  }

  void _showWaitingDialog(String accountLabel) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _WaitingDialog(
        accountLabel: accountLabel,
        onCancel: () {
          Navigator.of(ctx).pop();
          ref.read(authNotifierProvider.notifier).resetError();
          setState(() => _connectingName = null);
        },
      ),
    );
  }

  void _cancelLogin() {
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
    ref.read(authNotifierProvider.notifier).resetError();
    setState(() => _connectingName = null);
  }

  // ── Build ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final authState    = ref.watch(authNotifierProvider);
    final isConnecting = authState.isLoading || _connectingName != null;

    // Fermer le dialog si l'auth est terminée (succès ou erreur)
    if (!authState.isLoading && _connectingName != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        if (mounted) setState(() => _connectingName = null);
      });
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF0F4FF),
      body: SafeArea(
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
              decoration: const BoxDecoration(
                color: _boxBlue,
                borderRadius: BorderRadius.only(
                  bottomLeft:  Radius.circular(24),
                  bottomRight: Radius.circular(24),
                ),
              ),
              child: const Column(
                children: [
                  Text('📦', style: TextStyle(fontSize: 52)),
                  SizedBox(height: 8),
                  Text(
                    'PulseStorage',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Gérez vos documents Box de manière sécurisée',
                    style: TextStyle(fontSize: 12, color: Color(0xCCFFFFFF)),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),

            // ── Corps ────────────────────────────────────────
            Expanded(
              child: _dbLoading
                  ? const Center(child: CircularProgressIndicator())
                  : Column(
                      children: [
                        const SizedBox(height: 16),

                        // Bannière erreur
                        if (authState.error != null && !isConnecting)
                          _ErrorBanner(
                            message:   authState.error!,
                            onDismiss: () => ref
                                .read(authNotifierProvider.notifier)
                                .resetError(),
                          ),

                        // Barre actions
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    'Choisir un compte',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.grey[700],
                                    ),
                                  ),
                                  const Spacer(),
                                  if (!_dbUnlocked)
                                    TextButton.icon(
                                      onPressed: isConnecting ? null : _unlockDb,
                                      icon: const Icon(Icons.lock_open, size: 18),
                                      label: const Text('Déverrouiller'),
                                    ),
                                  IconButton(
                                    onPressed: isConnecting ? null : _showConnectionsManager,
                                    icon: const Icon(Icons.link),
                                    tooltip: 'Gérer les connexions',
                                  ),
                                ],
                              ),
                              Text(
                                '💡 Appui long sur un compte pour configurer ses dossiers locaux',
                                style: TextStyle(fontSize: 10, color: Colors.grey[400]),
                              ),
                            ],
                          ),
                        ),

                        // Info box
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 4,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEFF6FF),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: const Color(0xFFBFDBFE)),
                            ),
                            child: const Row(
                              children: [
                                Icon(Icons.open_in_browser,
                                    color: Color(0xFF1D4ED8), size: 16),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Le navigateur s\'ouvrira pour vous connecter à Box. '
                                    'Revenez ensuite dans l\'app.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF1E40AF),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                        const SizedBox(height: 8),

                        // Liste des clients
                        Expanded(
                          child: _clients.isEmpty
                              ? const Center(
                                  child: Text(
                                    'Aucune connexion configurée.\n'
                                    'Appuyez sur 🔗 pour en ajouter une.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.grey),
                                  ),
                                )
                              : ListView.separated(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 4,
                                  ),
                                  itemCount: _clients.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 8),
                                  itemBuilder: (_, i) {
                                    final c    = _clients[i];
                                    final name = c['name'] ?? '';
                                    return _ClientCard(
                                      name:         name,
                                      label:        c['label'] ?? name,
                                      isConnecting: _connectingName == name,
                                      isDisabled:   isConnecting &&
                                                    _connectingName != name,
                                      onTap: () => _connectClient(c),
                                      onLongPress: () => _configureLocalFolders(name),
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _showConnectionsManager() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _ConnectionsManagerSheet(
        db:        _db,
        onChanged: _loadAllClients,
        onUnlock:  _unlockDb,
      ),
    );
  }
}

// ── Dialog d'attente navigateur ───────────────────────────

class _WaitingDialog extends StatefulWidget {
  final String       accountLabel;
  final VoidCallback onCancel;

  const _WaitingDialog({
    required this.accountLabel,
    required this.onCancel,
  });

  @override
  State<_WaitingDialog> createState() => _WaitingDialogState();
}

class _WaitingDialogState extends State<_WaitingDialog>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  int _seconds = 0;
  late final _timer = Timer.periodic(const Duration(seconds: 1), (_) {
    if (mounted) setState(() => _seconds++);
  });

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
  }

  @override
  void dispose() {
    _pulse.dispose();
    _timer.cancel();
    super.dispose();
  }

  String get _elapsed {
    final m = _seconds ~/ 60;
    final s = _seconds % 60;
    return m > 0
        ? '$m min ${s.toString().padLeft(2, '0')} s'
        : '$s s';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Icône animée
              AnimatedBuilder(
                animation: _pulse,
                builder: (_, __) => Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF0061D5)
                        .withOpacity(0.1 + 0.1 * _pulse.value),
                  ),
                  child: const Icon(
                    Icons.open_in_browser,
                    color: Color(0xFF0061D5),
                    size: 36,
                  ),
                ),
              ),
              const SizedBox(height: 20),

              const Text(
                'Connexion en cours…',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),

              Text(
                widget.accountLabel,
                style: const TextStyle(
                  color: Color(0xFF0061D5),
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 12),

              Text(
                'Connectez-vous dans le navigateur,\npuis revenez ici automatiquement.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey[600],
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 8),

              // Chrono
              Text(
                'Attente : $_elapsed',
                style: TextStyle(fontSize: 12, color: Colors.grey[400]),
              ),
              const SizedBox(height: 20),

              // Barre de progression indéfinie
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(
                  backgroundColor: Color(0xFFE8EDF8),
                  valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF0061D5)),
                  minHeight: 4,
                ),
              ),
              const SizedBox(height: 20),

              // Bouton annuler
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: widget.onCancel,
                  icon: const Icon(Icons.close, size: 18),
                  label: const Text('Annuler'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: const BorderSide(color: Colors.red),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Bannière d'erreur ─────────────────────────────────────

class _ErrorBanner extends StatelessWidget {
  final String       message;
  final VoidCallback onDismiss;

  const _ErrorBanner({required this.message, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFCA5A5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: Color(0xFFB91C1C)),
            ),
          ),
          GestureDetector(
            onTap: onDismiss,
            child: const Icon(Icons.close, size: 16, color: Colors.red),
          ),
        ],
      ),
    );
  }
}

// ── Carte client ──────────────────────────────────────────

class _ClientCard extends StatelessWidget {
  final String       name;
  final String       label;
  final bool         isConnecting;
  final bool         isDisabled;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _ClientCard({
    required this.name,
    required this.label,
    required this.isConnecting,
    required this.isDisabled,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: isDisabled ? 0.4 : 1.0,
      duration: const Duration(milliseconds: 200),
      child: Card(
        elevation: isConnecting ? 3 : 1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: isConnecting
              ? const BorderSide(color: Color(0xFF0061D5), width: 1.5)
              : BorderSide.none,
        ),
        child: InkWell(
          onTap:       isDisabled ? null : onTap,
          onLongPress: isDisabled ? null : onLongPress,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 42, height: 42,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.account_circle,
                      color: Color(0xFF0061D5), size: 26),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14)),
                      Text(name,
                          style: TextStyle(
                            fontSize: 11, color: Colors.grey[600])),
                    ],
                  ),
                ),
                if (isConnecting)
                  const SizedBox(
                    width: 20, height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(
                          Color(0xFF0061D5)),
                    ),
                  )
                else
                  const Icon(Icons.chevron_right,
                      color: Color(0xFF0061D5), size: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Gestionnaire de connexions ────────────────────────────

class _ConnectionsManagerSheet extends ConsumerStatefulWidget {
  final ConnectionsDB        db;
  final VoidCallback         onChanged;
  final Future<bool> Function() onUnlock;

  const _ConnectionsManagerSheet({
    required this.db,
    required this.onChanged,
    required this.onUnlock,
  });

  @override
  ConsumerState<_ConnectionsManagerSheet> createState() =>
      _ConnectionsManagerSheetState();
}

class _ConnectionsManagerSheetState
    extends ConsumerState<_ConnectionsManagerSheet> {
  List<BoxConnection> _connections = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!widget.db.isLocked) {
      _connections = await widget.db.all();
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _refresh() async {
    final conns = await widget.db.all();
    if (mounted) setState(() => _connections = conns);
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.65,
      minChildSize:     0.4,
      maxChildSize:     0.9,
      expand:           false,
      builder: (ctx, scrollCtrl) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40, height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const Text('Gérer les connexions',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
              'Apps Box (developer.box.com) · Redirect URI : '
              'http://localhost:8080/callback',
              style: TextStyle(color: Colors.grey[600], fontSize: 12),
            ),
            const SizedBox(height: 16),

            if (widget.db.isLocked)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3CD),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.lock, color: Color(0xFF856404), size: 18),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'La base de connexions est verrouillée. '
                            'Déverrouillez-la pour voir, modifier ou '
                            'ajouter des connexions.',
                            style: TextStyle(fontSize: 12, color: Color(0xFF856404)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () async {
                              final ok = await widget.onUnlock();
                              if (ok && mounted) {
                                setState(() {});
                                await _load();
                              }
                            },
                            icon:  const Icon(Icons.lock_open, size: 18),
                            label: const Text('Déverrouiller'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF856404),
                              foregroundColor: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _showCreatePasswordDialog(),
                            icon:  const Icon(Icons.password, size: 18),
                            label: const Text('Créer MdP'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF856404),
                              side: const BorderSide(color: Color(0xFF856404)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            else ...[
              // Liste des connexions existantes
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _connections.isEmpty
                        ? const Center(
                            child: Text(
                              'Aucune connexion enregistrée.',
                              style: TextStyle(color: Colors.grey),
                            ),
                          )
                        : ListView.separated(
                            controller: scrollCtrl,
                            itemCount: _connections.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 6),
                            itemBuilder: (_, i) {
                              final c = _connections[i];
                              return _ConnectionTile(
                                connection: c,
                                onEdit: () => _showEditDialog(c),
                                onDelete: () => _confirmDelete(c),
                              );
                            },
                          ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _showAddDialog,
                  icon:  const Icon(Icons.add),
                  label: const Text('Ajouter une connexion'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0061D5),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _showCreatePasswordDialog() async {
    final ctrl1 = TextEditingController();
    final ctrl2 = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Créer un mot de passe'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Choisissez un mot de passe pour protéger vos connexions.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller:  ctrl1,
              obscureText: true,
              decoration:  const InputDecoration(
                labelText: 'Mot de passe', prefixIcon: Icon(Icons.lock)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller:  ctrl2,
              obscureText: true,
              decoration:  const InputDecoration(
                labelText: 'Confirmer', prefixIcon: Icon(Icons.lock_outline)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () {
              if (ctrl1.text.isEmpty) return;
              if (ctrl1.text != ctrl2.text) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Les mots de passe ne correspondent pas.')),
                );
                return;
              }
              Navigator.pop(ctx, true);
            },
            child: const Text('Créer'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl1.text.isNotEmpty) {
      // Unlock = créer une nouvelle base avec ce mot de passe
      final unlocked = await widget.db.unlock(ctrl1.text);
      if (unlocked && mounted) {
        // Mémoriser le mot de passe
        await ref.read(tokenServiceProvider).saveDbPassword(ctrl1.text);
        setState(() {});
        await _load();
        widget.onChanged();
      }
    }
  }

  void _showAddDialog() {
    showDialog(
      context: context,
      builder: (_) => _AddConnectionDialog(
        db: widget.db, onSaved: _refresh,
      ),
    );
  }

  void _showEditDialog(BoxConnection conn) {
    showDialog(
      context: context,
      builder: (_) => _AddConnectionDialog(
        db: widget.db, onSaved: _refresh, existing: conn,
      ),
    );
  }

  Future<void> _confirmDelete(BoxConnection conn) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Supprimer la connexion'),
        content: Text(
          'Supprimer « ${conn.description.isNotEmpty ? conn.description : conn.name} » ?\n'
          'Les fichiers sur Box ne seront pas affectés.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Supprimer',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.db.delete(conn.name);
      await _refresh();
    }
  }
}

// ── Tuile d'une connexion ──────────────────────────────────

class _ConnectionTile extends StatelessWidget {
  final BoxConnection connection;
  final VoidCallback  onEdit;
  final VoidCallback  onDelete;

  const _ConnectionTile({
    required this.connection,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final label = connection.description.isNotEmpty
        ? connection.description
        : connection.name;
    final hasFolder1 = connection.localFolder.isNotEmpty;
    final hasFolder2 = connection.localFolder2.isNotEmpty;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: onEdit,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 38, height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.cloud_outlined,
                    color: Color(0xFF0061D5), size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13)),
                    Text(connection.name,
                        style: TextStyle(fontSize: 11, color: Colors.grey[600])),
                    if (hasFolder1)
                      Row(
                        children: [
                          const Icon(Icons.folder, size: 12, color: Colors.grey),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              connection.localFolder,
                              style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    if (hasFolder2)
                      Row(
                        children: [
                          const Icon(Icons.folder_open, size: 12, color: Colors.grey),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              connection.localFolder2,
                              style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline,
                    color: Colors.red, size: 20),
                tooltip: 'Supprimer',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              ),
              const Icon(Icons.chevron_right, color: Colors.grey, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Dialogue ajout / édition d'une connexion ───────────────

class _AddConnectionDialog extends ConsumerStatefulWidget {
  final ConnectionsDB   db;
  final VoidCallback    onSaved;
  final BoxConnection?  existing;

  const _AddConnectionDialog({
    required this.db,
    required this.onSaved,
    this.existing,
  });

  @override
  ConsumerState<_AddConnectionDialog> createState() =>
      _AddConnectionDialogState();
}

class _AddConnectionDialogState
    extends ConsumerState<_AddConnectionDialog> {
  late final _nameCtrl         = TextEditingController(text: widget.existing?.name ?? '');
  late final _descCtrl         = TextEditingController(text: widget.existing?.description ?? '');
  late final _clientIdCtrl     = TextEditingController(
      text: widget.existing != null
          ? ObfuscationKey.deobfuscate(widget.existing!.clientIdEnc)
          : '');
  late final _clientSecretCtrl = TextEditingController(
      text: widget.existing != null
          ? ObfuscationKey.deobfuscate(widget.existing!.clientSecretEnc)
          : '');
  late final _folder1Ctrl      = TextEditingController(text: widget.existing?.localFolder ?? '');
  late final _folder2Ctrl      = TextEditingController(text: widget.existing?.localFolder2 ?? '');

  bool _saving = false;
  bool get _isEditing => widget.existing != null;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _clientIdCtrl.dispose();
    _clientSecretCtrl.dispose();
    _folder1Ctrl.dispose();
    _folder2Ctrl.dispose();
    super.dispose();
  }

  Future<void> _pickFolder(TextEditingController ctrl) async {
    try {
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Choisir un dossier local',
      );
      if (path != null && mounted) {
        setState(() => ctrl.text = path);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Impossible d\'ouvrir le sélecteur : $e')),
        );
      }
    }
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || _clientIdCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nom et Client ID obligatoires.')),
      );
      return;
    }

    // Vérifier que les dossiers locaux existent s'ils sont renseignés
    for (final ctrl in [_folder1Ctrl, _folder2Ctrl]) {
      final path = ctrl.text.trim();
      if (path.isNotEmpty && !Directory(path).existsSync()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Dossier introuvable : $path')),
        );
        return;
      }
    }

    setState(() => _saving = true);

    final base = widget.existing ?? const BoxConnection(name: '');
    await widget.db.upsert(base.copyWith(
      name:            name,
      description:     _descCtrl.text.trim(),
      clientIdEnc:     ObfuscationKey.obfuscate(_clientIdCtrl.text.trim()),
      clientSecretEnc: ObfuscationKey.obfuscate(_clientSecretCtrl.text.trim()),
      localFolder:     _folder1Ctrl.text.trim(),
      localFolder2:    _folder2Ctrl.text.trim(),
    ));

    // Synchroniser aussi vers le stockage léger indépendant, pour que
    // les dossiers restent accessibles même si la BDD chiffrée n'est
    // pas déverrouillée à une reconnexion future (mot de passe non
    // mémorisé) — voir TokenService.saveLocalFolders.
    await ref.read(tokenServiceProvider).saveLocalFolders(
      name,
      folder1: _folder1Ctrl.text.trim(),
      folder2: _folder2Ctrl.text.trim(),
    );

    widget.onSaved();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_isEditing ? 'Modifier la connexion' : 'Nouvelle connexion Box'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Nom / email', prefixIcon: Icon(Icons.person)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _descCtrl,
              decoration: const InputDecoration(
                labelText: 'Label affiché (optionnel)',
                prefixIcon: Icon(Icons.label)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _clientIdCtrl,
              decoration: const InputDecoration(
                labelText: 'Client ID Box', prefixIcon: Icon(Icons.vpn_key)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _clientSecretCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Client Secret Box', prefixIcon: Icon(Icons.lock)),
            ),
            const Divider(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Dossiers locaux (synchronisation)',
                style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600,
                  color: Colors.grey[700],
                ),
              ),
            ),
            const SizedBox(height: 8),
            _FolderField(
              controller: _folder1Ctrl,
              label:      'Dossier principal',
              onBrowse:   () => _pickFolder(_folder1Ctrl),
            ),
            const SizedBox(height: 8),
            _FolderField(
              controller: _folder2Ctrl,
              label:      'Dossier secondaire (optionnel)',
              onBrowse:   () => _pickFolder(_folder2Ctrl),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18, height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Enregistrer'),
        ),
      ],
    );
  }
}

// ── Champ de sélection de dossier ──────────────────────────

class _FolderField extends StatelessWidget {
  final TextEditingController controller;
  final String                 label;
  final VoidCallback           onBrowse;

  const _FolderField({
    required this.controller,
    required this.label,
    required this.onBrowse,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextField(
            controller: controller,
            readOnly: true,
            style: const TextStyle(fontSize: 12),
            decoration: InputDecoration(
              labelText:  label,
              prefixIcon: const Icon(Icons.folder_outlined, size: 20),
              isDense:    true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12, vertical: 12,
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          onPressed: onBrowse,
          icon: const Icon(Icons.more_horiz),
          tooltip: 'Parcourir',
          style: IconButton.styleFrom(
            backgroundColor: const Color(0xFFEFF6FF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      ],
    );
  }
}

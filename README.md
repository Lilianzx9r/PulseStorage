# PulseStorage — Flutter

Portage Flutter de l'application BeeWare BoxDrive.
Explorateur de fichiers Box.com avec chiffrement transparent.
**Multiplateforme : Windows, Android, iOS, macOS, Linux.**

---

## Prérequis

- Flutter SDK ≥ 3.0
- Dart SDK ≥ 3.0
- Un compte développeur Box → https://developer.box.com

---

## Configuration obligatoire (avant de compiler)

### 1. Créer une application Box OAuth2

1. Aller sur https://developer.box.com → **My Apps** → **Create New App**
2. Choisir **Custom App** → **Standard OAuth 2.0**
3. Dans **Redirect URIs**, ajouter : `http://localhost`
4. Récupérer le **Client ID** et le **Client Secret**

### 2. Renseigner les credentials

Éditer `lib/services/constants.dart` :

```dart
static const String clientId     = 'VOTRE_CLIENT_ID';
static const String clientSecret = 'VOTRE_CLIENT_SECRET';
```

### 3. (Optionnel) Changer le package name Android

- `android/app/build.gradle` → `applicationId`

---

## Installation & lancement

```bash
flutter pub get

# Windows
flutter run -d windows

# Android
flutter run -d <device_id>

# Release APK
flutter build apk --release

# Release Windows
flutter build windows --release
```

---

## Comment fonctionne l'authentification

L'app démarre un **serveur HTTP local** sur un port aléatoire, ouvre
l'URL Box OAuth dans le navigateur système, puis capte le code de
callback sur `http://localhost:<port>/callback`.

Cette approche fonctionne sur **toutes les plateformes** sans plugin natif.

Dans Box Developer Console, enregistrez simplement `http://localhost`
comme URI de redirection (sans port — Box accepte n'importe quel port
sur localhost).

---

## Architecture

```
lib/
├── main.dart                    # Init sqflite_common_ffi + CryptoService
├── models/
│   ├── box_item.dart
│   ├── connection.dart
│   └── token_data.dart
├── services/
│   ├── constants.dart           # URLs Box, clé obfuscation XOR
│   ├── obfuscation.dart         # XOR + base64 (=BeeWare)
│   ├── token_service.dart       # flutter_secure_storage
│   ├── auth_service.dart        # OAuth2 via serveur HTTP local + url_launcher
│   ├── box_repository.dart      # API Box (Dio)
│   ├── crypto_service.dart      # Chiffrement XOR fichiers/noms
│   ├── crypto_repository.dart   # Couche chiffrement transparente
│   └── connections_db.dart      # SQLite in-memory + PBKDF2+XOR+HMAC
├── providers/
│   └── app_providers.dart       # Riverpod providers + Notifiers
├── screens/
│   ├── login_screen.dart
│   └── file_browser_screen.dart
└── widgets/
    ├── file_list_tile.dart
    ├── status_bar.dart
    └── upload_progress_overlay.dart
```

---

## Dépendances principales

| Package                  | Rôle                                      |
|--------------------------|-------------------------------------------|
| `flutter_riverpod`       | State management                          |
| `url_launcher`           | Ouvre le navigateur pour OAuth2           |
| `shelf`                  | Serveur HTTP local (callback OAuth)       |
| `flutter_secure_storage` | Tokens + clé crypto                       |
| `dio`                    | Client HTTP                               |
| `sqflite_common_ffi`     | SQLite multiplateforme (Windows inclus)   |
| `file_picker`            | Sélection fichiers à uploader             |
| `open_filex`             | Ouverture fichiers téléchargés            |
| `crypto`                 | HMAC-SHA256, PBKDF2                       |
| `path_provider`          | Chemins dossiers système                  |

---

## Chiffrement

Algorithme **identique** à BeeWare :
- **Clé** : 32 octets aléatoires dans `flutter_secure_storage`
- **Données** : XOR cyclique
- **Noms fichiers** : `<nom_b64>__<taille>__<epoch_ms>__<ext_b64>.enc`
- **Noms dossiers** : `<nom_b64>.dir`
- **BDD connexions** : PBKDF2-SHA256 (200k iter) + XOR stream + HMAC-SHA256

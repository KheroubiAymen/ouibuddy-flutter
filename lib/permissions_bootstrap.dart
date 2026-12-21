// lib/permissions_bootstrap.dart
import 'dart:io';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PermissionsBootstrap {
  static const _askedOnceKey = 'asked_permissions_once';

  /// Appelle-moi au démarrage de l’app.
  static Future<void> askOnFirstLaunch() async {
    final prefs = await SharedPreferences.getInstance();
    final askedAlready = prefs.getBool(_askedOnceKey) ?? false;
    if (askedAlready) return;

    // ⚠️ Ne demande que l’essentiel au boot (le reste via file/image pickers)
    final List<Permission> toRequest = [
      Permission.microphone, // 🎤
      Permission.camera, // 📷
      Permission.notification, // 🔔 (Android 13+)
    ];

    // Facultatif : stockage (utile sur Android ≤ 12 si tu lis en direct des fichiers)
    if (Platform.isAndroid) {
      toRequest.add(Permission.storage);
    }

    final statuses = await toRequest.request();

    // Si l’utilisateur a "Ne plus demander" sur au moins une permission, propose d’ouvrir les réglages.
    final permanentlyDenied = statuses.values.any((s) => s.isPermanentlyDenied);
    if (permanentlyDenied) {
      // Ici tu pourrais afficher un dialog; minimalisme: on ouvre les réglages direct.
      await openAppSettings();
    }

    // On ne repose plus la question au prochain lancement.
    await prefs.setBool(_askedOnceKey, true);
  }
}

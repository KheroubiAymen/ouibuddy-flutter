// NotificationService.dart
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// ⏰ Timezone (pour planifier précisément à 18:00 local)
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tzdata;

class NotificationService {
  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  // =========================
  // INIT + PERMISSIONS
  // =========================
  static Future<void> initialize() async {
    print('🔔 Initialisation des notifications système...');

    // Android
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    // iOS
    const DarwinInitializationSettings initializationSettingsIOS =
        DarwinInitializationSettings(
      requestSoundPermission: true,
      requestBadgePermission: true,
      requestAlertPermission: true,
      requestCriticalPermission: false,
      defaultPresentAlert: true,
      defaultPresentSound: true,
      defaultPresentBadge: true,
      onDidReceiveLocalNotification: onDidReceiveLocalNotification,
    );

    const InitializationSettings initializationSettings =
        InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsIOS,
    );

    await _notifications.initialize(
      initializationSettings,
      onDidReceiveNotificationResponse: _handleNotificationClick,
    );

    await _requestPermissions();
    await _createNotificationChannel();

    // ⏰ Timezone locale (nécessaire pour 18:00)
    try {
      tzdata.initializeTimeZones();
    } catch (_) {}

    print('✅ Notifications système initialisées');
  }

  static void onDidReceiveLocalNotification(
    int id,
    String? title,
    String? body,
    String? payload,
  ) async {
    print('📱 [iOS] Notification reçue: $title');
  }

  static Future<void> _requestPermissions() async {
    try {
      final status = await Permission.notification.status;
      if (status.isDenied || status.isRestricted) {
        final res = await Permission.notification.request();
        print('🔐 Permission notification: $res');
      }

      if (Platform.isIOS) {
        final IOSFlutterLocalNotificationsPlugin? iosImpl =
            _notifications.resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>();
        if (iosImpl != null) {
          await iosImpl.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
            critical: false,
          );
        }
      }
    } catch (e) {
      print('❌ Erreur demande permissions: $e');
    }
  }

  static Future<bool> areNotificationsEnabled() async {
    try {
      final status = await Permission.notification.status;
      return status.isGranted;
    } catch (e) {
      print('❌ Erreur vérification permissions: $e');
      return false;
    }
  }

  static Future<bool> requestPermissions() async {
    try {
      final res = await Permission.notification.request();
      if (Platform.isIOS) {
        final IOSFlutterLocalNotificationsPlugin? iosImpl =
            _notifications.resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>();
        if (iosImpl != null) {
          await iosImpl.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
            critical: false,
          );
        }
      }
      return res.isGranted;
    } catch (e) {
      print('❌ Erreur requestPermissions: $e');
      return false;
    }
  }

  static Future<void> _createNotificationChannel() async {
    if (!Platform.isAndroid) return;
    try {
      const AndroidNotificationChannel channel = AndroidNotificationChannel(
        'ouibuddy_high_importance',
        'OuiBuddy Notifications',
        description: 'Notifications importantes de l\'application OuiBuddy',
        importance: Importance.high,
        enableVibration: true,
        playSound: true,
        showBadge: true,
      );
      final AndroidFlutterLocalNotificationsPlugin? androidImplementation =
          _notifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidImplementation != null) {
        await androidImplementation.createNotificationChannel(channel);
        print('📺 Canal notification Android créé');
      }
    } catch (e) {
      print('❌ Erreur création canal Android: $e');
    }
  }

  // =========================
  // HELPERS GÉNÉRAUX
  // =========================
  static String _pad2(int n) => n.toString().padLeft(2, '0');
  static String _formatDate(DateTime d) =>
      '${d.year}-${_pad2(d.month)}-${_pad2(d.day)}';
  static DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);
  static DateTime _startOfWeek(DateTime d) {
    final diff = d.weekday - DateTime.monday;
    return _startOfDay(d).subtract(Duration(days: diff));
  }

  /// ⚙️ Reset du verrou “digest envoyé aujourd’hui” (utile en MODE TEST)
  static Future<void> clearTodayDigestLock(int profileId) async {
    final prefs = await SharedPreferences.getInstance();
    final key =
        'digest_sent_profile_${profileId}_${_formatDate(DateTime.now())}';
    await prefs.remove(key);
  }

  // =========================
  // API D'AFFICHAGE
  // =========================
  static Future<void> showNotification({
    required int id,
    required String title,
    required String body,
    String? payload,
    bool isImportant = false,
    String? bigText,
  }) async {
    try {
      final NotificationDetails details = NotificationDetails(
        android: Platform.isAndroid
            ? AndroidNotificationDetails(
                'ouibuddy_high_importance',
                'OuiBuddy Notifications',
                channelDescription:
                    'Notifications importantes de l\'application OuiBuddy',
                importance: isImportant ? Importance.max : Importance.high,
                priority: isImportant ? Priority.max : Priority.high,
                icon: '@mipmap/ic_launcher',
                color: Colors.blue,
                enableVibration: true,
                playSound: true,
                showWhen: true,
                styleInformation: bigText != null
                    ? BigTextStyleInformation(
                        bigText,
                        summaryText: 'OuiBuddy',
                        contentTitle: title,
                      )
                    : null,
              )
            : null,
        iOS: Platform.isIOS
            ? DarwinNotificationDetails(
                presentAlert: true,
                presentBadge: true,
                presentSound: true,
                sound: 'default',
                subtitle: 'OuiBuddy',
                threadIdentifier: 'ouibuddy_general',
                interruptionLevel: isImportant
                    ? InterruptionLevel.timeSensitive
                    : InterruptionLevel.active,
              )
            : null,
      );

      await _notifications.show(
        id,
        title,
        body,
        details,
        payload: payload,
      );
      print('✅ Notification locale affichée (id=$id)');
    } catch (e) {
      print('❌ Erreur showNotification: $e');
    }
  }

  static Future<void> showWelcomeNotification(
      String firstName, int userId) async {
    try {
      final enabled = await areNotificationsEnabled();
      if (!enabled) {
        if (!await requestPermissions()) return;
      }
      await showNotification(
        id: 100 + userId,
        title: '👋 Salut $firstName !',
        body: 'Connexion réussie ! Vous êtes sur votre dashboard OuiBuddy.',
        bigText:
            'Bienvenue sur OuiBuddy ! Vous êtes maintenant connecté avec succès et sur votre dashboard.',
        payload: 'welcome_$userId',
        isImportant: false,
      );
    } catch (e) {
      print('❌ Erreur showWelcomeNotification: $e');
    }
  }

  static Future<void> showTestNotification(String firstName) async {
    await showNotification(
      id: 999,
      title: '🧪 Test OuiBuddy ${Platform.isIOS ? "🍎" : "🤖"}',
      body:
          'Notification de test pour $firstName - Tout fonctionne sur ${Platform.isIOS ? "iOS" : "Android"} !',
      payload: 'test_notification',
      isImportant: false,
    );
  }

  static Future<void> showImportantNotification({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    await showNotification(
      id: id,
      title: title,
      body: body,
      payload: payload,
      isImportant: true,
    );
  }

  static void _handleNotificationClick(NotificationResponse details) {
    final payload = details.payload ?? '';
    print('🔔 Notification cliquée: $payload');
    // 👉 navigation selon payload si besoin
  }

  static Future<void> openNotificationSettings() async {
    try {
      await openAppSettings();
      print('🔧 Ouverture des paramètres de l’app');
    } catch (e) {
      print('❌ Erreur ouverture paramètres: $e');
    }
  }

  static Future<void> cancelNotification(int id) async {
    try {
      await _notifications.cancel(id);
      print('✅ Notification $id annulée');
    } catch (e) {
      print('❌ Erreur annulation notification $id: $e');
    }
  }

  static Future<void> cancelAllNotifications() async {
    try {
      await _notifications.cancelAll();
      print('✅ Toutes les notifications annulées');
    } catch (e) {
      print('❌ Erreur annulation toutes notifications: $e');
    }
  }

  static Future<List<PendingNotificationRequest>>
      getPendingNotifications() async {
    try {
      final pending = await _notifications.pendingNotificationRequests();
      print('📋 ${pending.length} notifications en attente');
      return pending;
    } catch (e) {
      print('❌ Erreur récupération notifications en attente: $e');
      return [];
    }
  }

  static Future<void> runFullTest(String firstName, int userId) async {
    print('🧪 === DÉBUT TEST COMPLET NOTIFS ===');
    try {
      bool enabled = await areNotificationsEnabled();
      if (!enabled) enabled = await requestPermissions();
      if (!enabled) {
        print('❌ Permissions manquantes - stop test');
        return;
      }
      await showWelcomeNotification(firstName, userId);
      await Future.delayed(const Duration(seconds: 1));
      await showTestNotification(firstName);
      await Future.delayed(const Duration(seconds: 1));
      await showImportantNotification(
        id: 995,
        title: '🚨 Test Important ${Platform.isIOS ? "🍎" : "🤖"}',
        body: 'Notification critique pour $firstName',
        payload: 'test_important',
      );
      final pending = await getPendingNotifications();
      print('📋 Pending après tests: ${pending.length}');
      print('✅ === FIN TEST COMPLET NOTIFS ===');
    } catch (e) {
      print('❌ Erreur runFullTest: $e');
    }
  }

  // ==============================================================
  // 🔥 DIGEST D'ÉVALUATIONS (logique type “job” Laravel)
  // ==============================================================

  /// VERSION 0bis — PROGRAMMATION à 18:00 (local) depuis une liste en mémoire.
  /// Re-appelle cette méthode chaque fois que la liste change (login/refresh)
  /// pour que le digest du soir soit à jour.
  static const int _dailyDigestBaseId = 700000; // base + profileId

  static Future<void> scheduleDailyDigestFromListAt18({
    required int profileId,
    required String firstName,
    required List<EvalLight> evaluations,
    bool isParent = false,
  }) async {
    final enabled = await areNotificationsEnabled();
    if (!enabled && !await requestPermissions()) return;

    try {
      tzdata.initializeTimeZones();
    } catch (_) {}

    final built = _buildDigestFromList(
      firstName: firstName,
      isParent: isParent,
      evaluations: evaluations,
    );

    final now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, 18, 0, 0);
    if (scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }

    await _notifications.cancel(_dailyDigestBaseId + profileId);

    await _notifications.zonedSchedule(
      _dailyDigestBaseId + profileId,
      built.title,
      built.shortBody,
      scheduled,
      NotificationDetails(
        android: AndroidNotificationDetails(
          'ouibuddy_high_importance',
          'OuiBuddy Notifications',
          channelDescription:
              'Notifications importantes de l\'application OuiBuddy',
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(
            built.bigText,
            contentTitle: built.title,
            summaryText: 'OuiBuddy',
          ),
          icon: '@mipmap/ic_launcher',
          color: Colors.blue,
          enableVibration: true,
          playSound: true,
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
          sound: 'default',
          threadIdentifier: 'evaluation_digest',
          interruptionLevel: InterruptionLevel.active,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: 'evaluation_digest:$profileId:${_formatDate(DateTime.now())}',
    );

    print('✅ Digest quotidien programmé pour $scheduled (profile=$profileId)');
  }

  static _BuiltDigest _buildDigestFromList({
    required String firstName,
    required bool isParent,
    required List<EvalLight> evaluations,
  }) {
    final now = DateTime.now();
    int dUntil(DateTime d) =>
        _startOfDay(d).difference(_startOfDay(now)).inDays;

    final j1 = <EvalLight>[];
    final j2 = <EvalLight>[];
    final j3 = <EvalLight>[];
    for (final e in evaluations) {
      final du = dUntil(e.evaluationDate);
      if (du == 1) j1.add(e);
      if (du == 2) j2.add(e);
      if (du == 3) j3.add(e);
    }

    final lines = <String>[];
    String section(int d) => d == 1 ? '👉 Demain' : '📅 Dans $d jours';
    String line(EvalLight e) {
      final mat = e.topic ?? 'Évaluation';
      final desc = (e.description ?? '').trim();
      final dateFmt = e.formattedDate ?? _formatDate(e.evaluationDate);
      final label = desc.isEmpty ? mat : '$mat · $desc';
      return '  ${_emojiForCategory(mat)} $label — $dateFmt';
    }

    if (j1.isNotEmpty) {
      lines.add(section(1));
      lines.addAll(j1.map(line));
    }
    if (j2.isNotEmpty) {
      lines.add(section(2));
      lines.addAll(j2.map(line));
    }
    if (j3.isNotEmpty) {
      lines.add(section(3));
      lines.addAll(j3.map(line));
    }

    final title = '📚 Petit point révisions du jour';
    final greeting = isParent
        ? 'Bonsoir 👋 Voici les évaluations qui approchent :'
        : 'Bonsoir $firstName 👋 Voici les évaluations qui approchent :';

    if (lines.isEmpty) {
      final msg = 'Aucune évaluation dans les 3 prochains jours.';
      return _BuiltDigest(title: title, shortBody: msg, bigText: msg);
    }

    final bigText = '$greeting\n\n${lines.join('\n')}\n\n'
        '${isParent ? "N’hésitez pas à l’encourager 🙏" : "Pense à réviser 💪"}';

    final shortBody = (lines.length > 8)
        ? '$greeting\n\n${lines.take(8).join('\n')}\n\n👇 +${lines.length - 8} autres évals'
        : bigText;

    return _BuiltDigest(title: title, shortBody: shortBody, bigText: bigText);
  }

  /// VERSION 1 — digest immédiat depuis une liste déjà chargée en mémoire.
  static Future<void> showEvaluationDigestFromList({
    required int profileId,
    required String firstName,
    required List<EvalLight> evaluations,
    bool isParent = false,
    bool force = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final todayKey = _formatDate(DateTime.now());
    final idemKey = 'digest_sent_profile_${profileId}_$todayKey';
    if (!force && (prefs.getBool(idemKey) ?? false)) {
      print('⏭️ Digest déjà envoyé aujourd\'hui pour profil $profileId');
      return;
    }

    final enabled = await areNotificationsEnabled();
    if (!enabled && !await requestPermissions()) return;

    final now = DateTime.now();
    int dUntil(DateTime d) =>
        _startOfDay(d).difference(_startOfDay(now)).inDays;

    final j1 = <EvalLight>[];
    final j2 = <EvalLight>[];
    final j3 = <EvalLight>[];
    for (final e in evaluations) {
      final du = dUntil(e.evaluationDate);
      if (du == 1) j1.add(e);
      if (du == 2) j2.add(e);
      if (du == 3) j3.add(e);
    }

    final lines = <String>[];
    String section(int d) => d == 1 ? '👉 Demain' : '📅 Dans $d jours';
    String line(EvalLight e) {
      final mat = e.topic ?? 'Évaluation';
      final desc = (e.description ?? '').trim();
      final dateFmt = e.formattedDate ?? _formatDate(e.evaluationDate);
      final label = desc.isEmpty ? mat : '$mat · $desc';
      // ✅ FIX EMOJI : utilise la matière pour choisir l’emoji
      return '  ${_emojiForCategory(mat)} $label — $dateFmt';
    }

    if (j1.isNotEmpty) {
      lines.add(section(1));
      lines.addAll(j1.map(line));
    }
    if (j2.isNotEmpty) {
      lines.add(section(2));
      lines.addAll(j2.map(line));
    }
    if (j3.isNotEmpty) {
      lines.add(section(3));
      lines.addAll(j3.map(line));
    }

    final title = '📚 Petit point révisions du jour';
    final greeting = isParent
        ? 'Bonsoir 👋 Voici les évaluations qui approchent :'
        : 'Bonsoir $firstName 👋 Voici les évaluations qui approchent :';

    String shortBody;
    String bigText;

    if (lines.isEmpty) {
      shortBody = 'Aucune évaluation dans les 3 prochains jours.';
      bigText = shortBody;
    } else {
      bigText =
          '$greeting\n\n${lines.join('\n')}\n\n${isParent ? "N’hésitez pas à l’encourager 🙏" : "Pense à réviser 💪"}';
      if (lines.length > 8) {
        final remaining = lines.length - 8;
        shortBody =
            '$greeting\n\n${lines.take(8).join('\n')}\n\n👇 +$remaining autres évals';
      } else {
        shortBody = bigText;
      }
    }

    final int notifId = force
        ? (700000 + profileId + DateTime.now().millisecondsSinceEpoch % 1000)
        : (700000 + profileId);

    if (force) await prefs.remove(idemKey);

    await showNotification(
      id: notifId,
      title: title,
      body: shortBody,
      bigText: bigText,
      payload: 'evaluation_digest:$profileId:$todayKey',
      isImportant: false,
    );

    await prefs.setBool(idemKey, true);
    print('✅ Digest (from list) envoyé pour profil $profileId');
  }

  /// VERSION 2 — fetch serveur (digest direct OU fallback local).
  static Future<void> showEvaluationDigest({
    required String baseUrl,
    required int profileId,
    required String firstName,
    required bool isParent,
    String? authToken,
    bool force = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final todayKey = _formatDate(DateTime.now());
    final idemKey = 'digest_sent_profile_${profileId}_$todayKey';
    if (!force && (prefs.getBool(idemKey) ?? false)) {
      print('⏭️ Digest déjà envoyé aujourd\'hui pour profil $profileId');
      return;
    }

    final enabled = await areNotificationsEnabled();
    if (!enabled && !await requestPermissions()) return;

    final serverDigest = await _fetchServerDigest(
      baseUrl: baseUrl,
      profileId: profileId,
      isParent: isParent,
      authToken: authToken,
    );

    String title;
    String shortBody;
    String bigText;

    if (serverDigest != null) {
      title = serverDigest.title;
      shortBody = serverDigest.shortBody;
      bigText = serverDigest.bigText ?? serverDigest.shortBody;
    } else {
      final Map<int, List<_EvalItem>> byDay = await _fetchAndGroupEvaluations(
        baseUrl: baseUrl,
        profileId: profileId,
        authToken: authToken,
      );

      final _BuiltDigest built = _buildDigestLocally(
        firstName: firstName,
        isParent: isParent,
        byDay: byDay,
      );

      title = built.title;
      shortBody = built.shortBody;
      bigText = built.bigText;
    }

    final int notifId = force
        ? (700000 + profileId + DateTime.now().millisecondsSinceEpoch % 1000)
        : (700000 + profileId);

    if (force) await prefs.remove(idemKey);

    await showNotification(
      id: notifId,
      title: title,
      body: shortBody,
      bigText: bigText,
      payload: 'evaluation_digest:$profileId:$todayKey',
      isImportant: false,
    );

    await prefs.setBool(idemKey, true);
    print('✅ Digest (server/fallback) envoyé pour profil $profileId');
  }

  /// (Optionnel) Récap du vendredi pour la semaine suivante.
  static Future<void> showFridayRecapIfNeeded({
    required String baseUrl,
    required int profileId,
    required String firstName,
    required bool isParent,
    String? authToken,
    bool force = false,
  }) async {
    final now = DateTime.now();
    final isFriday = now.weekday == DateTime.friday;
    if (!isFriday && !force) {
      print('⏭️ Pas vendredi, récap sauté');
      return;
    }

    final nextMonday = _startOfWeek(now).add(const Duration(days: 7));
    final weekKey =
        'friday_recap_profile_${profileId}_${_formatDate(nextMonday)}';
    final prefs = await SharedPreferences.getInstance();
    if (!force && (prefs.getBool(weekKey) ?? false)) {
      print('⏭️ Récap déjà envoyé pour la semaine ${_formatDate(nextMonday)}');
      return;
    }

    final enabled = await areNotificationsEnabled();
    if (!enabled && !await requestPermissions()) return;

    final recap = await _fetchFridayRecapFromServer(
      baseUrl: baseUrl,
      profileId: profileId,
      isParent: isParent,
      authToken: authToken,
    );

    final title = '🗓️ Récap de la semaine';
    final bodyStudent =
        'Planifie la semaine sereinement 🌟 Pense à compléter l\'agenda des évaluations pour la semaine prochaine.';
    final bodyParent =
        'Planifiez la semaine sereinement 🌟 Pensez à compléter l\'agenda des évaluations pour la semaine prochaine.';
    final body = recap?.body ?? (isParent ? bodyParent : bodyStudent);

    await showNotification(
      id: 800000 + profileId,
      title: title,
      body: body,
      payload: 'friday_weekly_recap:$profileId:${_formatDate(nextMonday)}',
    );

    await prefs.setBool(weekKey, true);
    print('✅ Récap vendredi envoyé (profil $profileId)');
  }

  // --------------------------------------------------
  // Impl détaillée : appels API & construction digest
  // --------------------------------------------------
  static Future<_ServerDigest?> _fetchServerDigest({
    required String baseUrl,
    required int profileId,
    required bool isParent,
    String? authToken,
  }) async {
    try {
      final uri = Uri.parse(
          '$baseUrl/api/mobile/evaluations/digest?profile_id=$profileId&days=1,2,3&audience=${isParent ? "parent" : "student"}');
      final headers = <String, String>{
        'Accept': 'application/json',
        if (authToken != null && authToken.isNotEmpty)
          'Authorization': 'Bearer $authToken',
      };
      final resp = await http.get(uri, headers: headers).timeout(
            const Duration(seconds: 12),
          );
      if (resp.statusCode == 200) {
        final jsonMap = json.decode(resp.body);
        final title = (jsonMap['title'] ?? '').toString();
        final shortBody = (jsonMap['short_body'] ?? '').toString();
        final bigText = (jsonMap['big_text'] ?? '').toString();
        if (title.isNotEmpty && shortBody.isNotEmpty) {
          return _ServerDigest(
            title: title,
            shortBody: shortBody,
            bigText: bigText.isEmpty ? null : bigText,
          );
        }
      }
      print('ℹ️ Endpoint digest indisponible (${resp.statusCode})');
    } catch (e) {
      print('❌ Erreur _fetchServerDigest: $e');
    }
    return null;
  }

  // ✅ MANQUANTE AVANT : maintenant définie
  static Future<_ServerRecap?> _fetchFridayRecapFromServer({
    required String baseUrl,
    required int profileId,
    required bool isParent,
    String? authToken,
  }) async {
    try {
      final uri = Uri.parse(
          '$baseUrl/api/mobile/evaluations/friday-recap?profile_id=$profileId&audience=${isParent ? "parent" : "student"}');
      final headers = <String, String>{
        'Accept': 'application/json',
        if (authToken != null && authToken.isNotEmpty)
          'Authorization': 'Bearer $authToken',
      };
      final resp = await http.get(uri, headers: headers).timeout(
            const Duration(seconds: 12),
          );
      if (resp.statusCode == 200) {
        final jsonMap = json.decode(resp.body);
        final body = (jsonMap['body'] ?? '').toString();
        if (body.isNotEmpty) return _ServerRecap(body: body);
      } else {
        print('ℹ️ FridayRecap status ${resp.statusCode}');
      }
    } catch (e) {
      print('❌ Erreur _fetchFridayRecapFromServer: $e');
    }
    return null;
  }

  static Future<Map<int, List<_EvalItem>>> _fetchAndGroupEvaluations({
    required String baseUrl,
    required int profileId,
    String? authToken,
  }) async {
    final now = DateTime.now();
    final Map<int, List<_EvalItem>> byDay = {1: [], 2: [], 3: []};

    for (final d in [1, 2, 3]) {
      final dayStart = _startOfDay(now).add(Duration(days: d));
      final dayEnd =
          dayStart.add(const Duration(hours: 23, minutes: 59, seconds: 59));

      final items = await _fetchEvaluationsRange(
        baseUrl: baseUrl,
        profileId: profileId,
        from: dayStart,
        to: dayEnd,
        authToken: authToken,
      );
      byDay[d] = items;
    }
    return byDay;
  }

  static Future<List<_EvalItem>> _fetchEvaluationsRange({
    required String baseUrl,
    required int profileId,
    required DateTime from,
    required DateTime to,
    String? authToken,
  }) async {
    try {
      final uri = Uri.parse(
          '$baseUrl/api/mobile/evaluations?profile_id=$profileId&from=${from.toIso8601String()}&to=${to.toIso8601String()}');
      final headers = <String, String>{
        'Accept': 'application/json',
        if (authToken != null && authToken.isNotEmpty)
          'Authorization': 'Bearer $authToken',
      };
      final resp = await http.get(uri, headers: headers).timeout(
            const Duration(seconds: 12),
          );

      if (resp.statusCode == 200) {
        final list = json.decode(resp.body);
        if (list is List) {
          return list.map<_EvalItem>((e) {
            final dateStr =
                (e['evaluation_date'] ?? e['date'] ?? '').toString();
            final categoryName = (e['topic_category_name'] ??
                    e['topic_category']?['name'] ??
                    e['category'] ??
                    'Évaluation')
                .toString();
            final chapterName =
                (e['chapter_name'] ?? e['chapter']?['name'] ?? '').toString();
            final trackStatus = (e['track_status'] ?? '')
                .toString(); // "done" | "progress" | ""

            return _EvalItem(
              evaluationDate: DateTime.tryParse(dateStr),
              categoryName: categoryName,
              chapterName: chapterName,
              statusEmoji: _statusEmojiFromString(trackStatus),
            );
          }).toList();
        }
      }
      print('ℹ️ _fetchEvaluationsRange: status ${resp.statusCode}');
    } catch (e) {
      print('❌ Erreur _fetchEvaluationsRange: $e');
    }
    return [];
  }

  static _BuiltDigest _buildDigestLocally({
    required String firstName,
    required bool isParent,
    required Map<int, List<_EvalItem>> byDay,
  }) {
    final headers = {
      1: "👉 Demain",
      2: "📅 Dans 2 jours",
      3: "📅 Dans 3 jours"
    };
    final lines = <String>[];

    for (final d in [1, 2, 3]) {
      final evals = byDay[d] ?? const [];
      if (evals.isEmpty) continue;

      final section = <String>[];
      for (final ev in evals) {
        final emoji = _emojiForCategory(ev.categoryName);
        final label = ev.chapterName.isNotEmpty
            ? '$emoji ${ev.categoryName} · ${ev.chapterName}'
            : '$emoji ${ev.categoryName}';
        final status = ev.statusEmoji ?? '⏳';
        section.add('  $label $status');
      }
      if (section.isNotEmpty) {
        lines.add(headers[d]!);
        lines.addAll(section);
      }
    }

    final greeting = isParent
        ? "Bonsoir 👋 Voici les évaluations qui approchent :"
        : "Bonsoir $firstName 👋 Voici les évaluations qui approchent :";
    final footer =
        isParent ? "N'hésitez pas à l'encourager 🙏" : "Pense à réviser 💪";

    if (lines.isEmpty) {
      final title = "📝 ${isParent ? "Récap" : "Tes évaluations"}";
      final shortBody = "Aucune évaluation dans les 3 prochains jours.";
      return _BuiltDigest(
          title: title, shortBody: shortBody, bigText: shortBody);
    }

    final fullBody = '$greeting\n\n${lines.join("\n")}\n\n$footer';
    final needsTrunc = lines.length > 8;
    final shortBody = needsTrunc
        ? '$greeting\n\n${lines.take(8).join("\n")}\n\n👇 Glisse pour voir ${lines.length - 8} autres évals'
        : fullBody;

    return _BuiltDigest(
      title: "📚 Petit point révisions du jour",
      shortBody: shortBody,
      bigText: fullBody,
    );
  }

  // =========================
  // Utils (catégories/statut)
  // =========================
  static String _emojiForCategory(String name) {
    String s = name.toLowerCase();
    // normalisation simple des accents
    s = s
        .replaceAll(RegExp(r'[áàâä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll('ç', 'c');

    if (s.contains('francais') || s.contains('français')) return '✍️';
    if (s.contains('anglais') || s.contains('english')) return '🌍';
    if (s.contains('espagnol') || s.contains('spanish') || s.contains('espagn'))
      return '🇪🇸';
    if (s.contains('allemand') || s.contains('german')) return '🇩🇪';
    if (s.contains('math') || s.contains('mathematique')) return '🔢';
    if (s.contains('physique') || s.contains('physics')) return '⚛️';
    if (s.contains('chimie') || s.contains('chemie') || s.contains('chem'))
      return '🧪';
    if (s.contains('svt') ||
        s.contains('biologie') ||
        s.contains('science') ||
        s.contains('life')) return '🔬';
    if (s.contains('histoire') || s.contains('history')) return '🏛️';
    if (s.contains('geographie') ||
        s.contains('géographie') ||
        s.contains('geo ')) return '🌍';
    if (s.contains('eco') || s.contains('ses') || s.contains('economie'))
      return '💰';
    if (s.contains('philo')) return '🤔';
    if (s.contains('sport') || s.contains('eps')) return '⚽';
    if (s.contains('art') || s.contains('dessin')) return '🎨';
    if (s.contains('musique') || s.contains('music')) return '🎵';
    if (s.contains('techno') ||
        s.contains('informatique') ||
        s.contains('info')) return '💻';
    return '📚';
  }

  static String? _statusEmojiFromString(String status) {
    switch (status.toLowerCase()) {
      case 'done':
      case 'finished':
      case 'ok':
        return '✅';
      case 'progress':
      case 'working':
      case 'attempted':
        return '🔄';
      default:
        return null; // mappé ⏳ par défaut
    }
  }
}

// =========================
// POJOs simples
// =========================
class _EvalItem {
  final DateTime? evaluationDate;
  final String categoryName;
  final String chapterName;
  final String? statusEmoji;

  _EvalItem({
    required this.evaluationDate,
    required this.categoryName,
    required this.chapterName,
    required this.statusEmoji,
  });
}

class _BuiltDigest {
  final String title;
  final String shortBody;
  final String bigText;

  _BuiltDigest({
    required this.title,
    required this.shortBody,
    required this.bigText,
  });
}

class _ServerDigest {
  final String title;
  final String shortBody;
  final String? bigText;

  _ServerDigest({
    required this.title,
    required this.shortBody,
    this.bigText,
  });
}

class _ServerRecap {
  final String body;
  _ServerRecap({required this.body});
}

// ⚠️ Utilisé par showEvaluationDigestFromList() et pour la planification à 18h
class EvalLight {
  final int id;
  final DateTime evaluationDate;
  final String? description;
  final String? topic; // matière
  final String? formattedDate;

  EvalLight({
    required this.id,
    required this.evaluationDate,
    this.description,
    this.topic,
    this.formattedDate,
  });
}

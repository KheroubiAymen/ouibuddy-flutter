// FICHIER MODIFIÉ : background_notification_service.dart
// ➜ Transformé en "digest quotidien à 18h" (J+1 / J+2 / J+3) + mode test

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tz;
import 'dart:convert';
import 'notification_service.dart';

class BackgroundNotificationService {
  // --- NOUVEAUX CONSTANTES (digest 18h) ---
  static const String _digestChannelId = 'daily_digest_18h';
  static const int _digestNotificationId = 9100;
  static const int _digestHour = 18;
  static const int _digestMinute = 0;

  // Gardés pour compat ascendante (les méthodes existent encore)
  static const int _backgroundNotificationId = 5000; // n'est plus utilisé
  static const int _periodicReminderBaseId = 6000; // n'est plus utilisé

  // Initialiser le service (timezone + canal)
  static Future<void> initialize() async {
    print('🔄 Initialisation service notifications (digest 18h)...');
    try {
      tz.initializeTimeZones();
      await _createDigestNotificationChannel();
      print('✅ Service digest 18h initialisé');
    } catch (e) {
      print('❌ Erreur initialisation digest 18h: $e');
    }
  }

  // Créer le canal "Digest quotidien (18h)"
  static Future<void> _createDigestNotificationChannel() async {
    final FlutterLocalNotificationsPlugin notifications =
        FlutterLocalNotificationsPlugin();
    final AndroidFlutterLocalNotificationsPlugin? android =
        notifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();

    if (android != null) {
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _digestChannelId,
          'Digest quotidien (18h)',
          description: 'Récap unique à 18h : évaluations J+1 / J+2 / J+3',
          importance: Importance.high,
          enableVibration: true,
          playSound: true,
          showBadge: true,
        ),
      );
      print('📺 Canal "Digest quotidien (18h)" créé');
    }
  }

  // ======================================================================
  // 🔁 ➜ COMPAT ascendante : on garde les méthodes existantes mais on les
  //     redirige vers le DIGEST 18h (une seule notif / jour)
  // ======================================================================

  /// ⚠️ Anciennement : programme 21 rappels/8h.
  /// ➜ Maintenant : programme **1 digest** (18h) à partir des évaluations.
  /// Ajoute un paramètre optionnel [debugDelay] pour tester (ex: 1 minute).
  static Future<void> schedulePeriodicReminders({
    required String userName,
    required int userId,
    required List<Map<String, dynamic>> urgentEvaluations,
    Duration? debugDelay, // 👈 NOUVEAU pour test rapide
  }) async {
    // On annule l'ancien digest pour éviter doublons
    final notifications = FlutterLocalNotificationsPlugin();
    await notifications.cancel(_digestNotificationId);

    // Construire le digest (J+1/J+2/J+3)
    final _Digest digest =
        _buildDigest(userName: userName, evaluations: urgentEvaluations);

    // Si rien à dire, on ne programme pas
    if (digest.body == null || digest.body!.trim().isEmpty) {
      print('ℹ️ Aucun contenu pour le digest (J+1..J+3 vides) — pas de notif.');
      return;
    }

    // Calcule l’heure de planification
    final now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduledDate;
    if (debugDelay != null) {
      scheduledDate = now.add(debugDelay); // 👉 test immédiat
      print('🧪 Digest de test programmé pour: $scheduledDate');
    } else {
      scheduledDate = tz.TZDateTime(tz.local, now.year, now.month, now.day,
          _digestHour, _digestMinute, 0);
      if (scheduledDate.isBefore(now)) {
        scheduledDate = scheduledDate
            .add(const Duration(days: 1)); // demain 18h si 18h déjà passé
      }
      print('⏰ Digest 18h programmé pour: $scheduledDate');
    }

    // Programme la notification unique
    await notifications.zonedSchedule(
      _digestNotificationId,
      digest.title,
      digest.body,
      scheduledDate,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _digestChannelId,
          'Digest quotidien (18h)',
          channelDescription: 'Récap unique à 18h : J+1 / J+2 / J+3',
          importance: digest.isCritical ? Importance.max : Importance.high,
          priority: digest.isCritical ? Priority.max : Priority.high,
          icon: '@mipmap/ic_launcher',
          color: Colors.blue,
          enableVibration: true,
          playSound: true,
          styleInformation: BigTextStyleInformation(
            digest.bigText ?? digest.body ?? '',
            summaryText: 'OuiBuddy · Digest du jour',
            contentTitle: digest.title,
          ),
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
          sound: 'default',
          subtitle: 'OuiBuddy',
          threadIdentifier: 'evaluation_daily_digest',
          interruptionLevel: digest.isCritical
              ? InterruptionLevel.critical
              : InterruptionLevel.active,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: json.encode({
        'type': 'evaluation_daily_digest',
        'user_id': userId,
        'user_name': userName,
        'range_days': '1-3',
        'scheduled_at': scheduledDate.toIso8601String(),
      }),
    );

    print(
        '✅ Digest planifié (${digest.linesCount} lignes, critical=${digest.isCritical})');
  }

  /// Anciennement : reprogrammer périodiques si < 3 restantes.
  /// ➜ Maintenant : s’assure qu’un **digest** est bien planifié (au besoin replanifie).
  static Future<void> checkAndReschedule(
    String userName,
    int userId,
    List<dynamic> currentEvaluations, {
    Duration? debugDelay, // 👈 pour test
  }) async {
    try {
      final notifications = FlutterLocalNotificationsPlugin();
      final pending = await notifications.pendingNotificationRequests();

      final hasDigest = pending.any((p) => p.id == _digestNotificationId);
      print('📋 Digest trouvé: $hasDigest — pending=${pending.length}');

      if (!hasDigest) {
        // Prépare le format Map attendu (comme scheduleFromEvaluations)
        final urgentEvaluations = currentEvaluations
            .where((eval) =>
                (eval.isTomorrow == true) ||
                (eval.daysUntil != null &&
                    eval.daysUntil >= 1 &&
                    eval.daysUntil <= 3))
            .map((eval) => {
                  'id': eval.id,
                  'description': eval.description ?? 'Évaluation',
                  'topic': eval.topicCategory?.name ?? 'Matière',
                  'date': eval.evaluationDateFormatted,
                  'isToday': eval.isToday == true,
                  'isTomorrow': eval.isTomorrow == true,
                  'daysUntil': eval.daysUntil ?? 999,
                })
            .toList();

        print('🔄 Aucune notif digest en attente → replanification…');
        await schedulePeriodicReminders(
          userName: userName,
          userId: userId,
          urgentEvaluations: urgentEvaluations,
          debugDelay: debugDelay,
        );
      } else {
        print('✅ Digest déjà présent — aucune action.');
      }
    } catch (e) {
      print('❌ Erreur check/reschedule digest: $e');
    }
  }

  /// Anciennement : annuler tous les rappels 8h.
  /// ➜ Maintenant : annule **le digest**.
  static Future<void> cancelPeriodicReminders() async {
    final FlutterLocalNotificationsPlugin notifications =
        FlutterLocalNotificationsPlugin();
    try {
      await notifications.cancel(_digestNotificationId);
      print('✅ Digest 18h annulé');
    } catch (e) {
      print('❌ Erreur annulation digest: $e');
    }
  }

  /// Anciennement : programmer depuis objets Evaluation → periodic.
  /// ➜ Maintenant : programme **le digest** (tu peux passer debugDelay pour tester).
  static Future<void> scheduleFromEvaluations(
    String userName,
    int userId,
    List<dynamic> evaluations, {
    Duration? debugDelay, // 👈 NOUVEAU pour test
  }) async {
    try {
      final urgentEvaluations = evaluations
          .where((eval) =>
              (eval.isTomorrow == true) ||
              (eval.daysUntil != null &&
                  eval.daysUntil >= 1 &&
                  eval.daysUntil <= 3))
          .map((eval) => {
                'id': eval.id,
                'description': eval.description ?? 'Évaluation',
                'topic': eval.topicCategory?.name ?? 'Matière',
                'date': eval.evaluationDateFormatted,
                'isToday': eval.isToday == true,
                'isTomorrow': eval.isTomorrow == true,
                'daysUntil': eval.daysUntil ?? 999,
              })
          .toList();

      print(
          '📱 Programmation digest 18h depuis evaluations (${urgentEvaluations.length} urgentes)');
      await schedulePeriodicReminders(
        userName: userName,
        userId: userId,
        urgentEvaluations: urgentEvaluations,
        debugDelay: debugDelay,
      );
    } catch (e) {
      print('❌ Erreur programmation digest depuis évaluations: $e');
    }
  }

  /// Statut des notifs (adapté au digest)
  static Future<Map<String, dynamic>> getReminderStatus() async {
    try {
      final FlutterLocalNotificationsPlugin notifications =
          FlutterLocalNotificationsPlugin();
      final pending = await notifications.pendingNotificationRequests();
      final hasDigest = pending.any((p) => p.id == _digestNotificationId);

      return {
        'total_pending': pending.length,
        'has_digest': hasDigest,
        'digest_id': _digestNotificationId,
      };
    } catch (e) {
      print('❌ Erreur récupération statut (digest): $e');
      return {'total_pending': 0, 'has_digest': false, 'error': e.toString()};
    }
  }

  // ======================================================================
  // 🔧 Helpers : construction du digest (J+1 / J+2 / J+3)
  // ======================================================================

  static _Digest _buildDigest({
    required String userName,
    required List<Map<String, dynamic>> evaluations,
  }) {
    // Buckets J+1, J+2, J+3 (on ignore J0 ici)
    final byDay = <int, List<Map<String, dynamic>>>{1: [], 2: [], 3: []};
    for (final e in evaluations) {
      final int? d = (e['isTomorrow'] == true) ? 1 : (e['daysUntil'] as int?);
      if (d != null && d >= 1 && d <= 3) {
        byDay[d]!.add(e);
      }
    }

    final hasAny = byDay.values.any((l) => l.isNotEmpty);
    if (!hasAny) {
      return const _Digest(
        title: '📚 Petit point révisions du jour',
        body: null,
        bigText: null,
        isCritical: false,
        linesCount: 0,
      );
    }

    final headers = {
      1: '👉 Demain',
      2: '📅 Dans 2 jours',
      3: '📅 Dans 3 jours'
    };
    final lines = <String>[];

    for (final d in [1, 2, 3]) {
      final evals = byDay[d]!;
      if (evals.isEmpty) continue;

      lines.add(headers[d]!);
      for (final ev in evals) {
        final topic = (ev['topic'] as String?) ?? 'Matière';
        final desc = (ev['description'] as String?) ?? 'Évaluation';
        final chapterMaybe =
            ''; // (si tu as un champ de chapitre côté map, ajoute-le ici)
        final emoji = _emojiFor(topic);
        final label = chapterMaybe.isNotEmpty
            ? '$emoji $topic · $chapterMaybe'
            : '$emoji $topic';
        lines.add('  $label');
        lines.add('    $desc');
      }
    }

    final firstName = (userName).trim();
    final greeting = firstName.isNotEmpty
        ? 'Bonsoir $firstName 👋 Voici les évaluations qui approchent :'
        : 'Bonsoir 👋 Voici les évaluations qui approchent :';

    final footer = 'Pense à réviser 💪';
    final bigText = '$greeting\n\n${lines.join('\n')}\n\n$footer';

    // Version courte (on tronque si trop long)
    String body = bigText;
    final maxLines = 10;
    final bodyLines = body.split('\n');
    if (bodyLines.length > maxLines) {
      final remaining = bodyLines.length - maxLines;
      final short = bodyLines.take(maxLines).join('\n');
      body = '$short\n\n👇 Glisse pour voir $remaining lignes en plus';
    }

    final isCritical = (byDay[1]?.isNotEmpty ?? false);

    return _Digest(
      title: '📚 Petit point révisions du jour',
      body: body,
      bigText: bigText,
      isCritical: isCritical,
      linesCount: lines.length,
    );
  }

  static String _emojiFor(String categoryName) {
    final c = categoryName.toLowerCase();
    if (c.contains('français') || c.contains('francais')) return '✍️';
    if (c.contains('anglais')) return '🌍';
    if (c.contains('espagnol')) return '🇪🇸';
    if (c.contains('allemand')) return '🇩🇪';
    if (c.contains('math')) return '🔢';
    if (c.contains('physique')) return '⚛️';
    if (c.contains('chimie')) return '🧪';
    if (c.contains('svt') || c.contains('biolog') || c.contains('science'))
      return '🔬';
    if (c.contains('histoire')) return '🏛️';
    if (c.contains('géographie') || c.contains('geographie')) return '🌍';
    if (c.contains('éco') || c.contains('ses')) return '💰';
    if (c.contains('philo')) return '🤔';
    if (c.contains('sport') || c.contains('eps')) return '⚽';
    if (c.contains('art') || c.contains('dessin')) return '🎨';
    if (c.contains('musique')) return '🎵';
    if (c.contains('techno') || c.contains('info')) return '💻';
    return '📚';
  }
}

// Petit conteneur pour le digest
class _Digest {
  final String title;
  final String? body;
  final String? bigText;
  final bool isCritical;
  final int linesCount;

  const _Digest({
    required this.title,
    required this.body,
    required this.bigText,
    required this.isCritical,
    required this.linesCount,
  });
}

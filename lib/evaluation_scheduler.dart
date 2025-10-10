import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tz;
import 'dart:convert';
import 'evaluation_service.dart';
import 'notification_service.dart';
// optional mais conseillé pour éviter les doublons si votre app peut replanifier plusieurs fois dans la journée
import 'package:shared_preferences/shared_preferences.dart';

class EvaluationScheduler {
  // === Canaux & IDs dédiés au digest quotidien ===
  static const String _dailyDigestChannelId = 'evaluation_daily_digest';
  static const int _dailyDigestNotificationId = 9100; // unique / jour

  // Heure fixe du digest (18:00)
  static const int _digestHour = 18;
  static const int _digestMinute = 0;

  // ---------- PUBLIC API ----------

  /// À appeler au démarrage de l’app (main) ET après login.
  static Future<void> initialize() async {
    tz.initializeTimeZones();
    await _createNotificationChannels();
    // Rien d’automatique ici: on planifie explicitement le digest du jour avec `scheduleOrUpdateTodayDigest(...)`.
  }

  /// À appeler après login / refresh de session (idéalement chaque jour)
  /// - Récupère les évaluations à 3 jours
  /// - Construit le digest
  /// - Programme une seule notification aujourd’hui à 18:00 (ou demain si 18:00 est passé)
  static Future<void> scheduleOrUpdateTodayDigest({
    required dynamic webViewController,
    required int userId,
    String? userFirstName, // optionnel pour le "Bonsoir ..."
  }) async {
    final FlutterLocalNotificationsPlugin notifications =
        FlutterLocalNotificationsPlugin();

    // Idempotence soft: si déjà programmé pour aujourd’hui, on remplace proprement
    await notifications.cancel(_dailyDigestNotificationId);

    // Récup data (J+1..J+3)
    final evaluationsData = await EvaluationService.fetchEvaluationsViaWebView(
      webViewController,
      userId: userId,
      daysAhead: 3, // <= 3 jours suffisent pour le digest
    );

    if (evaluationsData == null) {
      debugPrint('❌ Impossible de récupérer les évaluations pour le digest.');
      return;
    }

    final evaluations = EvaluationService.parseEvaluations(evaluationsData);
    final filtered =
        evaluations.where((e) => e.daysUntil >= 1 && e.daysUntil <= 3).toList();

    // Construit le digest (title, body court affiché, bigText complet)
    final digest = _buildDigest(
      userFirstName: userFirstName,
      evaluations: filtered,
    );

    if (digest.body == null || digest.body!.trim().isEmpty) {
      debugPrint(
          'ℹ️ Aucun contenu de digest pour aujourd’hui (pas d’évaluations J+1..J+3).');
      return;
    }

    // Évite double envoi dans la journée si votre flux peut rappeler cette méthode plusieurs fois
    await _guardOnePerDay();

    // Calcule 18:00 local aujourd’hui (ou demain si passé)
    final now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduledDate = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      _digestHour,
      _digestMinute,
      0,
    );
    if (scheduledDate.isBefore(now)) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }

    // Programme UNE notif pour 18:00
    await notifications.zonedSchedule(
      _dailyDigestNotificationId,
      digest.title,
      digest.body,
      scheduledDate,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _dailyDigestChannelId,
          'Digest quotidien évaluations',
          channelDescription: 'Récap unique à 18h: J+1 / J+2 / J+3',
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
        'scheduled_at': scheduledDate.toIso8601String(),
        'range_days': '1-3',
      }),
    );

    debugPrint(
        '✅ Digest 18h programmé pour: $scheduledDate (${filtered.length} évals J+1..J+3)');
  }

  /// Optionnel: annule le digest programmé (utile pour déconnexion)
  static Future<void> cancelDailyDigest() async {
    final FlutterLocalNotificationsPlugin notifications =
        FlutterLocalNotificationsPlugin();
    await notifications.cancel(_dailyDigestNotificationId);
  }

  // ---------- IMPLÉMENTATION ----------

  static Future<void> _createNotificationChannels() async {
    final FlutterLocalNotificationsPlugin notifications =
        FlutterLocalNotificationsPlugin();
    final AndroidFlutterLocalNotificationsPlugin? android =
        notifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();

    if (android != null) {
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _dailyDigestChannelId,
          'Digest quotidien évaluations',
          description: 'Notification unique à 18h avec J+1/J+2/J+3',
          importance: Importance.high,
          enableVibration: true,
          playSound: true,
        ),
      );
      debugPrint('📺 Canal digest quotidien créé');
    }
  }

  // Empêche d’empiler plusieurs digests la même journée si la méthode est rappelée
  static Future<void> _guardOnePerDay() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final today = DateTime.now();
      final key = 'digest_scheduled_${today.year}-${today.month}-${today.day}';
      if (sp.getBool(key) == true) {
        // déjà planifié aujourd’hui → on laisse passer (car on cancel + replanifie dans la même méthode)
        return;
      }
      await sp.setBool(key, true);
    } catch (_) {
      // si SharedPreferences indispo, on continue sans bloquer
    }
  }

  // Construit le digest façon « ton Laravel »
  static _Digest _buildDigest({
    required List<dynamic> evaluations,
    String? userFirstName,
  }) {
    final headers = {
      1: "👉 Demain",
      2: "📅 Dans 2 jours",
      3: "📅 Dans 3 jours",
    };

    // bucket par daysUntil
    final byDay = <int, List<dynamic>>{1: [], 2: [], 3: []};
    for (final e in evaluations) {
      if (e.daysUntil >= 1 && e.daysUntil <= 3) {
        byDay[e.daysUntil]!.add(e);
      }
    }

    // S’il n’y a rien, on évite d’envoyer une notif vide
    final hasAny = byDay.values.any((l) => l.isNotEmpty);
    if (!hasAny) {
      return const _Digest(
          title: '📚 Petit point révisions du jour',
          body: null,
          bigText: null,
          isCritical: false);
    }

    final lines = <String>[];
    for (final d in [1, 2, 3]) {
      final evals = byDay[d]!;
      if (evals.isEmpty) continue;

      lines.add(headers[d]!);
      for (final ev in evals) {
        // On reprend: Matière + Description (chapitre si dispo dans votre modèle)
        final topic = ev.topicCategory?.name ?? 'Matière';
        final desc = ev.description ?? 'Évaluation';
        final emoji = _emojiFor(topic);
        final chapter = (ev.chapterName ?? '').toString().trim();
        final label =
            chapter.isNotEmpty ? '$emoji $topic · $chapter' : '$emoji $topic';
        lines.add('  $label');
        lines.add('    ${desc}');
      }
    }

    final String firstName = (userFirstName ?? '').trim();
    final greeting = firstName.isNotEmpty
        ? "Bonsoir $firstName 👋 Voici les évaluations qui approchent :"
        : "Bonsoir 👋 Voici les évaluations qui approchent :";

    final footer = "Pense à réviser 💪";
    final bigText = '$greeting\n\n${lines.join('\n')}\n\n$footer';

    // Version courte = on tronque si trop long
    String body = bigText;
    final maxLines = 10;
    final bodyLines = body.split('\n');
    if (bodyLines.length > maxLines) {
      final remaining = bodyLines.length - maxLines;
      final short = bodyLines.take(maxLines).join('\n');
      body = "$short\n\n👇 Glisse pour voir $remaining lignes en plus";
    }

    // Critique si J+1 présent
    final isCritical = (byDay[1]?.isNotEmpty ?? false);

    return _Digest(
      title: '📚 Petit point révisions du jour',
      body: body,
      bigText: bigText,
      isCritical: isCritical,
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

class _Digest {
  final String title;
  final String? body;
  final String? bigText;
  final bool isCritical;
  const _Digest({
    required this.title,
    required this.body,
    required this.bigText,
    required this.isCritical,
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tzdata;

// ✅ timezone du téléphone
import 'package:flutter_timezone/flutter_timezone.dart';

// ✅ IMPORTANT : on importe ton modèle Evaluation
import 'evaluation_service.dart';

class BackgroundNotificationService {
  static const String _digestChannelId = 'daily_digest_18h';
  static const int _digestNotificationId = 9100;

  static const int _digestHour = 18;
  static const int _digestMinute = 00;

  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;

  static Future<void> initialize({String? fallbackTimeZoneName}) async {
    if (_initialized) return;

    try {
      // 1) Timezones
      tzdata.initializeTimeZones();

      // ✅ priorité: timezone du téléphone
      String? tzName;
      try {
        tzName = await FlutterTimezone.getLocalTimezone();
      } catch (_) {
        tzName = null;
      }

      // fallback si tu passes un nom à la main
      tzName ??= (fallbackTimeZoneName != null &&
              fallbackTimeZoneName.trim().isNotEmpty)
          ? fallbackTimeZoneName.trim()
          : 'UTC';

      try {
        tz.setLocalLocation(tz.getLocation(tzName));
      } catch (_) {
        tz.setLocalLocation(tz.getLocation('UTC'));
      }

      debugPrint('🕒 tz.local = ${tz.local.name}');

      // 2) Init plugin (OBLIGATOIRE)
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosInit = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );
      const initSettings = InitializationSettings(
        android: androidInit,
        iOS: iosInit,
      );

      await _notifications.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (resp) {
          debugPrint('🔔 Digest clicked payload=${resp.payload}');
        },
      );

      // 3) Channel Android
      await _createDigestNotificationChannel();

      _initialized = true;
      debugPrint('✅ BackgroundNotificationService initialized');
    } catch (e) {
      debugPrint('❌ BackgroundNotificationService init error: $e');
    }
  }

  static Future<void> _createDigestNotificationChannel() async {
    if (!Platform.isAndroid) return;

    final AndroidFlutterLocalNotificationsPlugin? android =
        _notifications.resolvePlatformSpecificImplementation<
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
    }
  }

  // ============================================================
  // PUBLIC
  // ============================================================

  static Future<void> scheduleFromEvaluations(
    String userName,
    int profileId,
    List<dynamic> evaluations, {
    Duration? debugDelay,
  }) async {
    try {
      if (!_initialized) await initialize();

      final urgent = _toUrgentMaps(evaluations);

      debugPrint(
          '📌 scheduleFromEvaluations: total=${evaluations.length} urgent(1..3)=${urgent.length}');
      if (urgent.isNotEmpty) {
        for (final e in urgent.take(5)) {
          debugPrint(
              '   - ${e['daysUntil']}j | ${e['topic']} | ${e['description']} | ${e['date']}');
        }
      }

      await _scheduleDigest(
        userName: userName,
        profileId: profileId,
        urgentEvaluations: urgent,
        debugDelay: debugDelay,
      );
    } catch (e) {
      debugPrint('❌ scheduleFromEvaluations error: $e');
    }
  }

  static Future<void> checkAndReschedule(
    String userName,
    int profileId,
    List<dynamic> currentEvaluations, {
    Duration? debugDelay,
  }) async {
    try {
      if (!_initialized) await initialize();

      final pending = await _notifications.pendingNotificationRequests();
      final hasDigest = pending.any((p) => p.id == _digestNotificationId);

      if (hasDigest) {
        debugPrint('✅ Digest déjà planifié (id=$_digestNotificationId)');
        return;
      }

      debugPrint('🔄 Aucun digest pending → replanification');
      await scheduleFromEvaluations(userName, profileId, currentEvaluations,
          debugDelay: debugDelay);
    } catch (e) {
      debugPrint('❌ checkAndReschedule error: $e');
    }
  }

  static Future<void> cancelDailyDigest() async {
    if (!_initialized) await initialize();
    await _notifications.cancel(_digestNotificationId);
  }

  // ============================================================
  // CORE SCHEDULER
  // ============================================================

  static Future<void> _scheduleDigest({
    required String userName,
    required int profileId,
    required List<Map<String, dynamic>> urgentEvaluations,
    Duration? debugDelay,
  }) async {
    // ✅ évite doublons
    await _notifications.cancel(_digestNotificationId);

    final digest =
        _buildDigest(userName: userName, evaluations: urgentEvaluations);

    // Si rien à notifier → ne rien planifier (LOGIQUE INCHANGÉE)
    if (digest.body == null || digest.body!.trim().isEmpty) {
      debugPrint('ℹ️ Digest vide → pas de planification');
      return;
    }

    final now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduled;

    if (debugDelay != null) {
      scheduled = now.add(debugDelay);
    } else {
      scheduled = tz.TZDateTime(
          tz.local, now.year, now.month, now.day, _digestHour, _digestMinute);
      if (scheduled.isBefore(now)) {
        scheduled = scheduled.add(const Duration(days: 1));
      }
    }

    debugPrint('🕒 now=$now | scheduled=$scheduled | tz=${tz.local.name}');

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _digestChannelId,
        'Digest quotidien (18h)',
        channelDescription: 'Récap unique à 18h : J+1/J+2/J+3',
        importance: digest.isCritical ? Importance.max : Importance.high,
        priority: digest.isCritical ? Priority.max : Priority.high,
        icon: '@mipmap/ic_launcher',
        enableVibration: true,
        playSound: true,
        styleInformation: BigTextStyleInformation(
          digest.bigText ?? digest.body ?? '',
          contentTitle: digest.title,
          summaryText: 'OuiBuddy · Digest',
        ),
      ),
      iOS: const DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        sound: 'default',
        subtitle: 'OuiBuddy',
        threadIdentifier: 'evaluation_daily_digest',
      ),
    );

    final payload = json.encode({
      'type': 'evaluation_daily_digest',
      'profile_id': profileId,
      'scheduled_at': scheduled.toIso8601String(),
      'range_days': '1-3',
    });

    try {
      await _notifications.zonedSchedule(
        _digestNotificationId,
        digest.title,
        digest.body,
        scheduled,
        details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.time,
        payload: payload,
      );
      debugPrint(
          '✅ Digest planifié pour $scheduled (id=$_digestNotificationId)');
    } catch (e) {
      debugPrint('⚠️ exactAllowWhileIdle fail → fallback inexact: $e');
      await _notifications.zonedSchedule(
        _digestNotificationId,
        digest.title,
        digest.body,
        scheduled,
        details,
        androidScheduleMode: AndroidScheduleMode.inexact,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.time,
        payload: payload,
      );
      debugPrint('✅ Digest planifié (inexact) pour $scheduled');
    }

    // ✅ debug: voir si c’est bien pending
    final pending = await _notifications.pendingNotificationRequests();
    debugPrint('🧾 Pending IDs: ${pending.map((p) => p.id).toList()}');
  }

  // ============================================================
  // ✅ SEULE MODIF: "Évaluation" -> nom du chapitre si dispo
  // ============================================================

  static List<Map<String, dynamic>> _toUrgentMaps(List<dynamic> evaluations) {
    final list = <Map<String, dynamic>>[];

    for (final e in evaluations) {
      DateTime? dt;
      String topic = 'Matière';
      String desc = 'Évaluation';
      String dateStr = '';

      // ✅ chapitre (si on le trouve)
      String chapterName = '';

      if (e is Evaluation) {
        if (e.evaluationDate != null) {
          dt = DateTime(e.evaluationDate!.year, e.evaluationDate!.month,
              e.evaluationDate!.day);
          dateStr =
              e.evaluationDateFormatted ?? e.evaluationDate!.toIso8601String();
        } else if ((e.evaluationDateFormatted ?? '').isNotEmpty) {
          dt = _parseEvalDate(e.evaluationDateFormatted);
          dateStr = e.evaluationDateFormatted ?? '';
        }

        // (inchangé)
        desc = (e.description ?? 'Évaluation').toString();
        topic = (e.topicCategory?.name ?? 'Matière').toString();

        // ✅ on essaie de récupérer le chapitre sans casser si le champ n'existe pas
        try {
          final dyn = e as dynamic;
          final ch = dyn.chapter;
          final chName = ch?.name;
          if (chName != null) chapterName = chName.toString();
        } catch (_) {}

        try {
          final dyn = e as dynamic;
          final v1 = dyn.chapterName;
          if (v1 != null && v1.toString().trim().isNotEmpty) {
            chapterName = v1.toString();
          }
        } catch (_) {}

        try {
          final dyn = e as dynamic;
          final v2 = dyn.chapter_name;
          if (v2 != null && v2.toString().trim().isNotEmpty) {
            chapterName = v2.toString();
          }
        } catch (_) {}
      } else if (e is Map) {
        final raw = e['evaluation_date'] ?? e['evaluationDate'] ?? e['date'];
        dt = _parseEvalDate(raw);
        dateStr = raw?.toString() ?? '';

        // (inchangé)
        desc = (e['description'] ?? 'Évaluation').toString();
        topic = (e['topic'] ?? e['topic_category']?['name'] ?? 'Matière')
            .toString();

        // ✅ chapitre via JSON
        chapterName = (e['chapter_name'] ??
                e['chapterName'] ??
                e['chapter']?['name'] ??
                e['chapter']?['title'] ??
                '')
            .toString();
      }

      if (dt == null) continue;

      final daysUntil = _daysUntilFromDate(dt);
      if (daysUntil < 1 || daysUntil > 3) continue;

      // ✅ SEULE LIGNE IMPORTANTE:
      // si chapitre dispo -> on affiche le chapitre en bas, sinon on garde l'ancien desc
      final finalDesc =
          chapterName.trim().isNotEmpty ? chapterName.trim() : desc;

      list.add({
        'date': dateStr,
        'topic': topic,
        'description': finalDesc,
        'daysUntil': daysUntil,
      });
    }

    return list;
  }

  static int _daysUntilFromDate(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(d.year, d.month, d.day);
    return target.difference(today).inDays;
  }

  static DateTime? _parseEvalDate(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;

    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(s);
    if (m != null) {
      final y = int.parse(m.group(1)!);
      final mo = int.parse(m.group(2)!);
      final d = int.parse(m.group(3)!);
      return DateTime(y, mo, d);
    }

    final fr = RegExp(r'^(\d{1,2})\/(\d{1,2})\/(\d{4})$').firstMatch(s);
    if (fr != null) {
      final d = int.parse(fr.group(1)!);
      final mo = int.parse(fr.group(2)!);
      final y = int.parse(fr.group(3)!);
      return DateTime(y, mo, d);
    }

    final iso = DateTime.tryParse(s);
    if (iso != null) {
      return DateTime(iso.year, iso.month, iso.day);
    }

    return null;
  }

  static _Digest _buildDigest({
    required String userName,
    required List<Map<String, dynamic>> evaluations,
  }) {
    final byDay = <int, List<Map<String, dynamic>>>{1: [], 2: [], 3: []};

    for (final e in evaluations) {
      final d = e['daysUntil'] as int?;
      if (d != null && d >= 1 && d <= 3) byDay[d]!.add(e);
    }

    if (byDay.values.every((l) => l.isEmpty)) {
      return const _Digest(
        title: '📚 Petit point révisions du jour',
        body: null,
        bigText: null,
        isCritical: false,
      );
    }

    final headers = {
      1: '👉 Demain',
      2: '📅 Dans 2 jours',
      3: '📅 Dans 3 jours'
    };
    final lines = <String>[];

    for (final d in [1, 2, 3]) {
      if (byDay[d]!.isEmpty) continue;
      lines.add(headers[d]!);

      for (final ev in byDay[d]!) {
        final topic = (ev['topic'] ?? 'Matière').toString();
        final desc = (ev['description'] ?? 'Évaluation').toString();
        lines.add('  ${_emojiFor(topic)} $topic');
        lines.add('    $desc');
      }
    }

    final name = userName.trim();
    final greeting = name.isNotEmpty
        ? 'Bonsoir $name 👋 Voici les évaluations qui approchent :'
        : 'Bonsoir 👋 Voici les évaluations qui approchent :';

    final footer = 'Pense à réviser 💪';
    final bigText = '$greeting\n\n${lines.join('\n')}\n\n$footer';

    String body = bigText;
    final parts = body.split('\n');
    if (parts.length > 10) {
      final remain = parts.length - 10;
      body =
          '${parts.take(10).join('\n')}\n\n👇 Glisse pour voir $remain lignes en plus';
    }

    return _Digest(
      title: '📚 Petit point révisions du jour',
      body: body,
      bigText: bigText,
      isCritical: byDay[1]!.isNotEmpty,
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
    if (c.contains('svt') || c.contains('biolog') || c.contains('science')) {
      return '🔬';
    }
    if (c.contains('histoire')) return '🏛️';
    if (c.contains('géographie') || c.contains('geographie')) return '🌍';
    if (c.contains('philo')) return '🤔';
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

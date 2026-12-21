import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:workmanager/workmanager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

const String kDailyDigestTask = 'daily_digest_task';

// SharedPreferences keys
const String kDDBaseUrl = 'dd_base_url';
const String kDDProfileId = 'dd_profile_id';
const String kDDFirstName = 'dd_first_name';
const String kDDCookie = 'dd_cookie';

// Heure voulue
const int kDigestHour = 16;
const int kDigestMinute = 50;

class DailyDigestBackground {
  static Duration _delayToNextTime(int hour, int minute) {
    final now = DateTime.now();
    var next = DateTime(now.year, now.month, now.day, hour, minute);
    if (!next.isAfter(now)) next = next.add(const Duration(days: 1));
    return next.difference(now);
  }

  /// À appeler après login (quand tu as profileId + firstName + cookie)
  static Future<void> saveConfig({
    required String baseUrl,
    required int profileId,
    required String firstName,
    required String cookie,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kDDBaseUrl, baseUrl);
    await prefs.setInt(kDDProfileId, profileId);
    await prefs.setString(kDDFirstName, firstName);
    await prefs.setString(kDDCookie, cookie);
  }

  /// Programme la prochaine exécution à 03:55
  static Future<void> scheduleNextRun() async {
    final delay = _delayToNextTime(kDigestHour, kDigestMinute);

    // Remplace l'existant (évite doublons)
    await Workmanager().registerOneOffTask(
      'daily-digest-unique',
      kDailyDigestTask,
      initialDelay: delay,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.replace,
      backoffPolicy: BackoffPolicy.linear,
      backoffPolicyDelay: const Duration(minutes: 15),
    );
  }
}

String _emojiForCategory(String name) {
  final c = name.toLowerCase();
  if (c.contains('fran')) return '✍️';
  if (c.contains('math')) return '🔢';
  if (c.contains('phys')) return '⚛️';
  if (c.contains('chim')) return '🧪';
  if (c.contains('svt') || c.contains('bio')) return '🔬';
  if (c.contains('hist')) return '🏛️';
  if (c.contains('géo') || c.contains('geo')) return '🌍';
  if (c.contains('ang')) return '🌍';
  if (c.contains('philo')) return '🤔';
  if (c.contains('tech') || c.contains('info') || c.contains('nsi'))
    return '💻';
  return '📚';
}

Future<void> _showDigestNotification({
  required String title,
  required String bodyShort,
  required String bodyFull,
}) async {
  final plugin = FlutterLocalNotificationsPlugin();

  const init = InitializationSettings(
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
  );
  await plugin.initialize(settings: init);

  final androidDetails = AndroidNotificationDetails(
    'evaluation_digest',
    'Evaluation digest',
    channelDescription: 'Récap des évaluations à venir',
    importance: Importance.max,
    priority: Priority.high,
    styleInformation: BigTextStyleInformation(
      bodyFull,
      contentTitle: title,
      summaryText: 'Ouibuddy',
    ),
  );

  final details = NotificationDetails(android: androidDetails);

  await plugin.show(
    id: 9001, // id fixe => remplace la notif précédente
    title: title,
    body: bodyShort,
    notificationDetails: details,
  );
}

Future<Map<String, dynamic>?> _fetchUpcoming3Days({
  required String baseUrl,
  required String cookie,
}) async {
  final uri = Uri.parse(
    '$baseUrl/api/upcoming-evaluations?days_ahead=14&include_today=true&per_page=50',
  );

  final resp = await http.get(
    uri,
    headers: {
      'Accept': 'application/json',
      'Cookie': cookie,
    },
  );

  if (resp.statusCode != 200) return null;

  return json.decode(resp.body) as Map<String, dynamic>;
}

List<Map<String, dynamic>> _extractEvaluations(Map<String, dynamic> apiData) {
  // Supporte plusieurs formats
  final data = apiData['data'];
  if (data is List) return data.cast<Map<String, dynamic>>();

  final nested = apiData['data']?['data'];
  if (nested is List) return nested.cast<Map<String, dynamic>>();

  return [];
}

bool _isWithinNext3Days(DateTime dt) {
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day);
  final end = start.add(const Duration(days: 3, hours: 23, minutes: 59));
  return dt.isAfter(start.subtract(const Duration(seconds: 1))) &&
      dt.isBefore(end.add(const Duration(seconds: 1)));
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();

    try {
      final prefs = await SharedPreferences.getInstance();
      final baseUrl = prefs.getString(kDDBaseUrl);
      final profileId = prefs.getInt(kDDProfileId);
      final firstName = prefs.getString(kDDFirstName) ?? 'Utilisateur';
      final cookie = prefs.getString(kDDCookie);

      // Pas configuré (user jamais log)
      if (baseUrl == null ||
          profileId == null ||
          cookie == null ||
          cookie.isEmpty) {
        // re-planifie quand même
        await DailyDigestBackground.scheduleNextRun();
        return true;
      }

      final api = await _fetchUpcoming3Days(baseUrl: baseUrl, cookie: cookie);

      if (api == null) {
        // session expirée ou erreur réseau -> rien envoyer
        await DailyDigestBackground.scheduleNextRun();
        return true;
      }

      final evals = _extractEvaluations(api);

      // Filtre J+1..J+3
      final filtered = <Map<String, dynamic>>[];
      for (final e in evals) {
        final dateStr = (e['evaluation_date'] ?? '').toString();
        if (dateStr.isEmpty) continue;

        DateTime? dt;
        try {
          dt = DateTime.parse(dateStr);
        } catch (_) {
          continue;
        }

        if (_isWithinNext3Days(dt)) filtered.add(e);
      }

      if (filtered.isEmpty) {
        // Si tu veux une notif même quand vide, dé-commente:
        /*
        await _showDigestNotification(
          title: '📚 Petit point révisions',
          bodyShort: 'Aucune évaluation dans les 3 prochains jours ✅',
          bodyFull: 'Aucune évaluation dans les 3 prochains jours ✅',
        );
        */
        await DailyDigestBackground.scheduleNextRun();
        return true;
      }

      // Construit le message
      filtered.sort((a, b) {
        final da = DateTime.tryParse((a['evaluation_date'] ?? '').toString()) ??
            DateTime(2100);
        final db = DateTime.tryParse((b['evaluation_date'] ?? '').toString()) ??
            DateTime(2100);
        return da.compareTo(db);
      });

      final lines = <String>[];
      for (final e in filtered) {
        final topic =
            (e['topic_category']?['name'] ?? e['topic'] ?? 'Évaluation')
                .toString();
        final emoji = _emojiForCategory(topic);
        final dateStr = (e['evaluation_date'] ?? '').toString();
        final dt = DateTime.tryParse(dateStr);
        final when = dt == null
            ? ''
            : '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}';

        final chapter = (e['chapter']?['name'] ?? '').toString();
        final label = chapter.isNotEmpty ? '$topic · $chapter' : topic;

        lines.add('• $emoji $label ($when)');
      }

      final greeting = 'Bonjour $firstName 👋 Voici les évaluations à venir :';
      final fullBody =
          '$greeting\n\n${lines.join('\n')}\n\n💪 Pense à réviser !';
      final shortBody = lines.length > 6
          ? '$greeting\n\n${lines.take(6).join('\n')}\n\n👇 Ouvre pour voir la suite'
          : fullBody;

      await _showDigestNotification(
        title: '📚 Petit point révisions',
        bodyShort: shortBody,
        bodyFull: fullBody,
      );

      // Re-planifie pour demain 03:55
      await DailyDigestBackground.scheduleNextRun();
      return true;
    } catch (_) {
      // Même si erreur -> replanifie
      await DailyDigestBackground.scheduleNextRun();
      return true;
    }
  });
}

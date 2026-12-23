import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Recordatorios programados en el propio teléfono: suenan con la app cerrada y sin conexión.
class Notifications {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static bool get supported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  IOSFlutterLocalNotificationsPlugin? get _ios =>
      _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();

  Future<void> init() async {
    if (_ready || !supported) return;
    tzdata.initializeTimeZones();
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
            requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false),
      ),
    );
    _ready = true;
  }

  Future<bool> requestPermission() async {
    if (!supported) return false;
    await init();
    return await _android?.requestNotificationsPermission() ??
        await _ios?.requestPermissions(alert: true, badge: true, sound: true) ??
        false;
  }

  /// Identificador estable: reprogramar la misma tarea sustituye el aviso en vez de duplicarlo.
  static int idFor(String taskId) => int.parse(taskId.substring(0, 7), radix: 16);

  Future<Map<String, dynamic>> schedule(
      {required String taskId, required String title, required String body, required DateTime at}) async {
    if (!await requestPermission()) {
      return {'status': 'failed', 'detail': 'El usuario no ha permitido las notificaciones.'};
    }
    if (!at.isAfter(DateTime.now())) return {'status': 'failed', 'detail': 'Esa hora ya pasó.'};
    final exact = await _android?.canScheduleExactNotifications() ?? true;
    await _plugin.zonedSchedule(
      id: idFor(taskId), title: title, body: body.isEmpty ? null : body, payload: taskId,
      scheduledDate: tz.TZDateTime.from(at, tz.UTC),
      androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails('reminders', 'Recordatorios',
            channelDescription: 'Avisos que pides a Orvian', importance: Importance.max, priority: Priority.high),
        iOS: DarwinNotificationDetails(interruptionLevel: InterruptionLevel.timeSensitive),
      ),
    );
    return {
      'status': 'done',
      'detail': exact ? 'Aviso programado en el teléfono.' : 'Programado; Android puede retrasarlo unos minutos.',
    };
  }

  Future<void> cancel(String taskId) async {
    if (!supported) return;
    await init();
    await _plugin.cancel(id: idFor(taskId));
  }

  /// Al abrir la app: programa lo creado desde otro dispositivo o que no llegó a programarse.
  Future<void> sync(List<dynamic> tasks) async {
    if (!supported) return;
    await init();
    final allowed = await _android?.areNotificationsEnabled() ?? (await _ios?.checkPermissions())?.isEnabled ?? false;
    if (!allowed) return;
    for (final t in tasks.cast<Map<String, dynamic>>()) {
      final at = DateTime.tryParse('${t['due_at']}');
      if (t['notify'] == true && at != null && at.isAfter(DateTime.now())) {
        await schedule(taskId: t['id'] as String, title: t['title'] as String, body: '${t['notes'] ?? ''}', at: at);
      }
    }
  }
}

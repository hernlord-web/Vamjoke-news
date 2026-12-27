/// Local notifications for "digest ready" and briefing-ready events.
///
/// Every call is best-effort: notifications are optional and a missing
/// platform channel (tests, desktop without a tray) must never break sync.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  NotificationService({FlutterLocalNotificationsPlugin? plugin})
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialised = false;
  bool _failed = false;
  int _id = 1000;

  static const _channel = AndroidNotificationDetails(
    'vamjoke_digest',
    'Digest ready',
    channelDescription: 'Local notifications after a news sync or briefing',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
  );

  Future<bool> _ensure() async {
    if (_initialised) return true;
    if (_failed) return false;
    try {
      final ok = await _plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          linux: LinuxInitializationSettings(defaultActionName: 'Open Vamjoke News'),
          windows: WindowsInitializationSettings(
            appName: 'Vamjoke News',
            appUserModelId: 'Vamjoke.News.Desktop',
            guid: 'cb9a84cc-689a-591c-8edc-065fcca38642',
          ),
        ),
      );
      _initialised = ok ?? true;
      if (!_initialised) _failed = true;
      return _initialised;
    } catch (_) {
      _failed = true;
      return false;
    }
  }

  Future<void> notifyDigest(int count, {String body = ''}) async {
    if (count <= 0) return;
    if (!await _ensure()) return;
    try {
      await _plugin.show(
        ++_id,
        'Vamjoke News',
        body.isNotEmpty
            ? body
            : '$count new ${count == 1 ? 'story is' : 'stories are'} waiting in your digest.',
        const NotificationDetails(
          android: _channel,
          linux: LinuxNotificationDetails(),
          windows: WindowsNotificationDetails(),
        ),
      );
    } catch (_) {
      // Optional notification channel.
    }
  }

  Future<void> notifyBriefing(String text) async {
    final trimmed = prefixLine(text.trim(), 180);
    if (trimmed.isEmpty) return;
    if (!await _ensure()) return;
    try {
      await _plugin.show(
        ++_id,
        'Your briefing is ready',
        trimmed,
        const NotificationDetails(
          android: _channel,
          linux: LinuxNotificationDetails(),
          windows: WindowsNotificationDetails(),
        ),
      );
    } catch (_) {
      // Optional.
    }
  }

  Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }

  @visibleForTesting
  bool get initialised => _initialised;
}

String prefixLine(String s, int max) {
  final line = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.length <= max ? line : '${line.substring(0, max)}…';
}

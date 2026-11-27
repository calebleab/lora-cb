import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// The drop-down notification shown while a radio is connected. It runs as an Android
/// foreground service, which also keeps LoRa CB listening when the app is in the background.
class RadioNotification {
  static const _serviceId = 777;
  static const disconnectAction = 'disconnect';
  static String _lastTitle = '';
  static String _lastText = '';

  /// Call once at startup (before runApp is fine).
  static void init() {
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'loracb_radio',
        channelName: 'Radio status',
        channelDescription: 'Shows the connected radio and who is talking',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        autoRunOnBoot: false,
      ),
    );
  }

  /// [onAction] receives button ids (e.g. [disconnectAction]) pressed in the notification.
  static void listen(void Function(String action) onAction) {
    FlutterForegroundTask.addTaskDataCallback((data) {
      if (data is String) onAction(data);
    });
  }

  static Future<void> show(String title, String text) async {
    if (await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    _lastTitle = title;
    _lastText = text;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(notificationTitle: title, notificationText: text);
      return;
    }
    await FlutterForegroundTask.startService(
      serviceId: _serviceId,
      serviceTypes: const [ForegroundServiceTypes.connectedDevice],
      notificationTitle: title,
      notificationText: text,
      notificationIcon: const NotificationIcon(metaDataName: 'com.leabeater.lora_cb.NOTIFICATION_ICON'),
      notificationButtons: const [NotificationButton(id: disconnectAction, text: 'Disconnect')],
      callback: startRadioTaskHandler,
    );
  }

  /// Updates the text; skipped when nothing changed (the notification is updated often).
  static Future<void> update(String title, String text) async {
    if (title == _lastTitle && text == _lastText) return;
    _lastTitle = title;
    _lastText = text;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(notificationTitle: title, notificationText: text);
    }
  }

  static Future<void> hide() async {
    _lastTitle = '';
    _lastText = '';
    if (await FlutterForegroundTask.isRunningService) await FlutterForegroundTask.stopService();
  }
}

// Runs in the service's own isolate; it only forwards notification taps to the app.
@pragma('vm:entry-point')
void startRadioTaskHandler() {
  FlutterForegroundTask.setTaskHandler(_RadioTaskHandler());
}

class _RadioTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onNotificationButtonPressed(String id) => FlutterForegroundTask.sendDataToMain(id);

  @override
  void onNotificationPressed() => FlutterForegroundTask.launchApp();
}

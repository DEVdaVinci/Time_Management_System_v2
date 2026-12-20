import 'package:flutter/services.dart';

/// The Android adapter for local speech and time cues.
class DeviceServices {
  const DeviceServices();

  static const _channel = MethodChannel('tms/device');

  Future<String?> timeZone() => _channel.invokeMethod<String>('timeZone');

  Future<Map<String, bool>> capabilities() async {
    final result = await _channel.invokeMapMethod<String, bool>('capabilities');
    return result ?? {};
  }

  Future<void> requestMicrophone() => _channel.invokeMethod('requestMic');
  Future<void> requestNotifications() =>
      _channel.invokeMethod('requestNotifications');
  Future<void> requestExactAlarms() => _channel.invokeMethod('requestExact');

  Future<bool> scheduleCue(int id, DateTime time, String message,
      {String sound = 'default',
      bool spoken = false,
      bool opensCheckIn = false,
      int priority = 1,
      Duration? repeat}) async {
    return await _channel.invokeMethod<bool>('schedule', {
          'id': id,
          'at': time.millisecondsSinceEpoch,
          'message': message,
          'sound': sound,
          'spoken': spoken,
          'opensCheckIn': opensCheckIn,
          'priority': priority,
          'repeatMillis': repeat?.inMilliseconds ?? 0,
        }) ??
        false;
  }

  Future<void> cancelCue(int id) => _channel.invokeMethod('cancel', {'id': id});

  Future<List<int>> pendingCueIds() async =>
      await _channel.invokeListMethod<int>('pendingCueIds') ?? [];

  /// Returns true only once for a check-in notification tapped by the user.
  Future<bool> consumePendingCheckIn() async =>
      await _channel.invokeMethod<bool>('consumePendingCheckIn') ?? false;

  /// A warm notification tap asks Dart to consume the pending native request.
  /// Also call consumePendingCheckIn after the navigator becomes ready on launch.
  void setCheckInRequestHandler(Future<void> Function()? handler) {
    _channel.setMethodCallHandler(handler == null
        ? null
        : (call) async {
            if (call.method != 'checkInRequested') {
              throw MissingPluginException(call.method);
            }
            await handler();
          });
  }

  Future<String?> listen() => _channel.invokeMethod<String>('listen');
  Future<void> stopListening() => _channel.invokeMethod('stopListening');
  Future<void> speak(String text) =>
      _channel.invokeMethod('speak', {'text': text});
}

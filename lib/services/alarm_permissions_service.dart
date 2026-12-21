import 'dart:io';
import 'package:alarm/alarm.dart';
import 'package:flutter/services.dart';

class AlarmPermissionsService {
  static const MethodChannel _channel =
      MethodChannel('com.example.voice_memory_app/alarm_permissions');

  static Future<bool> canUseFullScreenIntent() async {
    if (!Platform.isAndroid) return true;
    try {
      final result = await _channel.invokeMethod<bool>('canUseFullScreenIntent');
      return result ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> openFullScreenIntentSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openFullScreenIntentSettings');
    } catch (_) {}
  }

  static Future<bool> canDrawOverlays() async {
    if (!Platform.isAndroid) return true;
    try {
      final result = await _channel.invokeMethod<bool>('canDrawOverlays');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openOverlaySettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openOverlaySettings');
    } catch (_) {}
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      final result =
          await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return result ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> openBatteryOptimizationSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openBatteryOptimizationSettings');
    } catch (_) {}
  }

  static Future<bool> launchAlarmRingActivity(AlarmSettings settings) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('launchAlarmRingActivity', {
        'id': settings.id,
        'title': settings.notificationSettings.title,
        'body': settings.notificationSettings.body,
        'stopLabel': settings.notificationSettings.stopButton ?? 'Stop Alarm',
        'snoozeLabel': settings.androidSnoozeDuration != null
            ? (settings.notificationSettings.androidSnoozeButton ?? 'Snooze 10m')
            : null,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}

import 'package:flutter/services.dart';

class AndroidSettingsSnapshot {
  const AndroidSettingsSnapshot({
    required this.moduleActive,
    required this.hookEnabled,
    required this.sharedPreferencesReady,
    required this.backgroundEnabled,
    required this.sdkInt,
    required this.frameworkName,
    required this.frameworkVersion,
    required this.systemScopeEnabled,
  });

  final bool moduleActive;
  final bool hookEnabled;
  final bool sharedPreferencesReady;
  final bool backgroundEnabled;
  final int sdkInt;
  final String? frameworkName;
  final String? frameworkVersion;
  final bool systemScopeEnabled;

  factory AndroidSettingsSnapshot.fromMap(Map<Object?, Object?> map) {
    return AndroidSettingsSnapshot(
      moduleActive: map['module_active'] == true,
      hookEnabled: map['hook_enabled'] == true,
      sharedPreferencesReady: map['shared_preferences_ready'] == true,
      backgroundEnabled: map['background_enabled'] == true,
      sdkInt: map['sdk_int'] as int? ?? 0,
      frameworkName: map['framework_name'] as String?,
      frameworkVersion: map['framework_version'] as String?,
      systemScopeEnabled: map['system_scope_enabled'] == true,
    );
  }
}

class AndroidSettingsBridge {
  static const MethodChannel _channel = MethodChannel(
    'more_clipboard/native_backend',
  );

  static Future<AndroidSettingsSnapshot> load() async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
      'getAndroidSettings',
    );
    return AndroidSettingsSnapshot.fromMap(raw ?? const {});
  }

  static Future<void> setLsposedClipboardEnabled(bool enabled) async {
    await _channel.invokeMethod<bool>('setLsposedClipboardEnabled', {
      'enabled': enabled,
    });
  }

  static Future<void> setBackgroundSyncEnabled(bool enabled) async {
    await _channel.invokeMethod<bool>('setBackgroundSyncEnabled', {
      'enabled': enabled,
    });
  }
}

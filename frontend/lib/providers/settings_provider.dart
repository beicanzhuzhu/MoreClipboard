import 'package:flutter/foundation.dart';

import '../core/coordinator/coordinator.dart';
import '../core/logging/app_logger.dart';
import '../core/message/messgae.dart';
import '../core/message/message_constants.dart';

class SettingsProvider extends ChangeNotifier implements MessageHandler {
  SettingsProvider({required AppCoordinator coordinator})
    : _coordinator = coordinator {
    _coordinator.registerHandler(this);
  }

  final AppCoordinator _coordinator;
  String _baseUrl = 'http://127.0.0.1:3100/api/v1';
  bool _syncCloudToLocalEnabled = false;
  bool _syncLocalToCloudEnabled = true;
  bool _notifyCloudUpdatesEnabled = true;
  bool _saving = false;
  String? _message;

  @override
  String get domain => MessageDomains.settings;

  String get baseUrl => _baseUrl;
  bool get syncCloudToLocalEnabled => _syncCloudToLocalEnabled;
  bool get syncLocalToCloudEnabled => _syncLocalToCloudEnabled;
  bool get notifyCloudUpdatesEnabled => _notifyCloudUpdatesEnabled;
  bool get saving => _saving;
  String? get message => _message;

  Future<void> requestStatus() {
    return _send(SettingsActions.status);
  }

  Future<void> setBaseUrl(String baseUrl) {
    return _set(SettingsActions.setServer, {'base_url': baseUrl.trim()});
  }

  Future<void> setSyncCloudToLocalEnabled(bool enabled) {
    return _set(SettingsActions.setSyncSettings, {
      'sync_cloud_to_local_enabled': enabled,
    });
  }

  Future<void> setSyncLocalToCloudEnabled(bool enabled) {
    return _set(SettingsActions.setSyncSettings, {
      'sync_local_to_cloud_enabled': enabled,
    });
  }

  Future<void> setNotifyCloudUpdatesEnabled(bool enabled) {
    return _set(SettingsActions.setSyncSettings, {
      'notify_cloud_updates_enabled': enabled,
    });
  }

  @override
  void handleMessage(Message message) {
    if (message.action != SettingsActions.settingsUpdated) return;
    final payload = message.payload;
    _baseUrl = payload['base_url'] as String? ?? _baseUrl;
    _syncCloudToLocalEnabled = payload['sync_cloud_to_local_enabled'] == true;
    _syncLocalToCloudEnabled = payload['sync_local_to_cloud_enabled'] != false;
    _notifyCloudUpdatesEnabled =
        payload['notify_cloud_updates_enabled'] != false;
    _message = payload['message'] as String?;
    _saving = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _coordinator.unregisterHandler(domain);
    super.dispose();
  }

  Future<void> _set(String action, Map<String, dynamic> payload) async {
    _saving = true;
    notifyListeners();
    try {
      await _send(action, payload);
    } catch (error) {
      _message = error.toString();
      _saving = false;
      notifyListeners();
    }
  }

  Future<void> _send(String action, [Map<String, dynamic> payload = const {}]) {
    AppLogger.debug('Requesting settings $action', name: 'settings_provider');
    return _coordinator.send(
      Message(
        domain: MessageDomains.settings,
        action: action,
        payload: payload,
      ),
    );
  }
}

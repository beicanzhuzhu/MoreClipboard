import 'package:flutter/foundation.dart';

import '../core/coordinator/coordinator.dart';
import '../core/logging/app_logger.dart';
import '../core/message/messgae.dart';
import '../core/message/message_constants.dart';

enum ConnectionStatus {
  disconnected,
  connecting,
  connected,
  reconnecting,
  error,
}

class ConnectionProvider extends ChangeNotifier implements MessageHandler {
  ConnectionProvider({required AppCoordinator coordinator})
    : _coordinator = coordinator {
    _coordinator.registerHandler(this);
  }

  final AppCoordinator _coordinator;
  ConnectionStatus _status = ConnectionStatus.disconnected;
  String? _errorMessage;

  ConnectionStatus get status => _status;
  String? get errorMessage => _errorMessage;

  @override
  String get domain => MessageDomains.connection;

  void setConnecting() {
    _status = ConnectionStatus.connecting;
    _errorMessage = null;
    notifyListeners();
  }

  void setConnected() {
    _status = ConnectionStatus.connected;
    _errorMessage = null;
    notifyListeners();
  }

  void setDisconnected() {
    _status = ConnectionStatus.disconnected;
    _errorMessage = null;
    notifyListeners();
  }

  void setReconnecting() {
    _status = ConnectionStatus.reconnecting;
    _errorMessage = null;
    notifyListeners();
  }

  void setError(String message) {
    _status = ConnectionStatus.error;
    _errorMessage = message;
    notifyListeners();
  }

  @override
  void handleMessage(Message message) {
    AppLogger.debug(
      'Handling connection message ${message.action} ${message.payload}',
      name: 'connection_provider',
    );
    switch (message.action) {
      case ConnectionActions.connecting:
        setConnecting();
        break;
      case ConnectionActions.connected:
        setConnected();
        break;
      case ConnectionActions.disconnected:
        setDisconnected();
        break;
      case ConnectionActions.reconnecting:
        setReconnecting();
        break;
      case ConnectionActions.error:
        setError(message.payload['message'] as String? ?? 'Socket error');
        break;
    }
  }

  @override
  void dispose() {
    _coordinator.unregisterHandler(domain);
    super.dispose();
  }
}

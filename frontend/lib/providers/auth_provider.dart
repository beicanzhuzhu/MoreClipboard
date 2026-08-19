import 'package:flutter/foundation.dart';

import '../core/coordinator/coordinator.dart';
import '../core/logging/app_logger.dart';
import '../core/message/messgae.dart';
import '../core/message/message_constants.dart';

class AuthProvider extends ChangeNotifier implements MessageHandler {
  AuthProvider({required AppCoordinator coordinator})
    : _coordinator = coordinator {
    _coordinator.registerHandler(this);
  }

  final AppCoordinator _coordinator;
  bool _authenticated = false;
  bool _busy = false;
  String? _username;
  String? _message;
  String _baseUrl = 'http://127.0.0.1:3100/api/v1';

  @override
  String get domain => MessageDomains.auth;

  bool get authenticated => _authenticated;
  bool get busy => _busy;
  String? get username => _username;
  String? get message => _message;
  String get baseUrl => _baseUrl;

  Future<void> requestStatus() {
    return _send(AuthActions.status);
  }

  Future<void> login({
    required String username,
    required String password,
    required String baseUrl,
  }) async {
    await _send(
      AuthActions.login,
      payload: {
        'username': username,
        'password': password,
        'base_url': baseUrl,
      },
      busy: true,
    );
  }

  Future<void> register({
    required String username,
    required String password,
    required String baseUrl,
  }) async {
    await _send(
      AuthActions.register,
      payload: {
        'username': username,
        'password': password,
        'base_url': baseUrl,
      },
      busy: true,
    );
  }

  Future<void> logout() async {
    await _send(AuthActions.logout, busy: true);
  }

  @override
  void handleMessage(Message message) {
    if (message.action != AuthActions.authUpdated) {
      return;
    }

    AppLogger.debug('Handling auth update', name: 'auth_provider');
    final user = (message.payload['user'] as Map?)?.cast<String, dynamic>();
    _authenticated = message.payload['authenticated'] == true;
    _baseUrl = message.payload['base_url'] as String? ?? _baseUrl;
    _username = user?['username'] as String?;
    _message = message.payload['message'] as String?;
    _busy = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _coordinator.unregisterHandler(domain);
    super.dispose();
  }

  Future<void> _send(
    String action, {
    Map<String, dynamic> payload = const {},
    bool busy = false,
  }) async {
    if (busy) {
      _busy = true;
      notifyListeners();
    }
    try {
      await _coordinator.send(
        Message(domain: MessageDomains.auth, action: action, payload: payload),
      );
    } catch (error) {
      _message = error.toString();
      _busy = false;
      notifyListeners();
    }
  }
}

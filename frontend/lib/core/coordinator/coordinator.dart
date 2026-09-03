import 'dart:async';

import '../backend/message_backend.dart';
import '../logging/app_logger.dart';
import '../message/messgae.dart';
import '../message/message_constants.dart';

abstract class MessageHandler {
  String get domain;

  void handleMessage(Message message);
}

class AppCoordinator {
  AppCoordinator({required MessageBackend backend}) : _backend = backend;

  final MessageBackend _backend;
  final Map<String, MessageHandler> _handlers = {};
  StreamSubscription<Message>? _subscription;
  bool _isStarted = false;

  void registerHandler(MessageHandler handler) {
    _handlers[handler.domain] = handler;
  }

  void unregisterHandler(String domain) {
    _handlers.remove(domain);
  }

  Future<void> start() async {
    if (_isStarted) {
      return;
    }

    AppLogger.debug('Starting coordinator', name: 'coordinator');
    _dispatchMessage(
      Message(
        domain: MessageDomains.connection,
        action: ConnectionActions.connecting,
        payload: const {},
      ),
    );

    try {
      _subscription = _backend.messageStream.listen(
        _dispatchMessage,
        onError: (Object error, StackTrace stackTrace) {
          AppLogger.error(
            'Coordinator observed socket message error',
            name: 'coordinator',
            error: error,
            stackTrace: stackTrace,
          );
          _dispatchMessage(
            Message(
              domain: MessageDomains.connection,
              action: ConnectionActions.error,
              payload: {'message': error.toString()},
            ),
          );
        },
      );
      for (final message in await _backend.start()) {
        _dispatchMessage(message);
      }
      _dispatchMessage(
        Message(
          domain: MessageDomains.connection,
          action: ConnectionActions.connected,
          payload: const {},
        ),
      );
      _isStarted = true;
      AppLogger.debug(
        'Coordinator started with platform backend',
        name: 'coordinator',
      );
    } catch (error) {
      AppLogger.error(
        'Coordinator failed to start',
        name: 'coordinator',
        error: error,
      );
      await _subscription?.cancel();
      _subscription = null;
      await _backend.stop();
      _dispatchMessage(
        Message(
          domain: MessageDomains.connection,
          action: ConnectionActions.error,
          payload: {'message': error.toString()},
        ),
      );
    }
  }

  Future<void> stop() async {
    AppLogger.debug('Stopping coordinator', name: 'coordinator');
    await _subscription?.cancel();
    _subscription = null;

    await _backend.stop();

    _isStarted = false;
  }

  Future<void> reconnect() async {
    AppLogger.debug('Reconnecting coordinator', name: 'coordinator');
    _dispatchMessage(
      Message(
        domain: MessageDomains.connection,
        action: ConnectionActions.reconnecting,
        payload: const {},
      ),
    );
    await stop();
    await start();
  }

  Future<void> send(Message message) async {
    AppLogger.debug(
      'Forwarding outbound message '
      '${message.domain}/${message.action} to platform backend',
      name: 'coordinator',
    );
    for (final response in await _backend.handle(message)) {
      _dispatchMessage(response);
    }
  }

  void _dispatchMessage(Message message) {
    AppLogger.debug(
      'Dispatching message ${message.domain}/${message.action}',
      name: 'coordinator',
    );
    final handler = _handlers[message.domain];
    handler?.handleMessage(message);
  }
}

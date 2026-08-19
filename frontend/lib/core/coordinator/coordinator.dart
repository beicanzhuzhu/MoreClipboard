import 'dart:async';

import '../backend/message_backend.dart';
import '../logging/app_logger.dart';
import '../message/messgae.dart';
import '../message/message_constants.dart';
import '../socket/socket_client.dart';

abstract class MessageHandler {
  String get domain;

  void handleMessage(Message message);
}

class AppCoordinator {
  AppCoordinator({SocketClient? socketClient, MessageBackend? backend})
    : _socketClient = socketClient,
      _backend = backend {
    _socketClient?.onConnected = () {
      _dispatchMessage(
        Message(
          domain: MessageDomains.connection,
          action: ConnectionActions.connected,
          payload: const {},
        ),
      );
    };
    _socketClient?.onDisconnected = () {
      _dispatchMessage(
        Message(
          domain: MessageDomains.connection,
          action: ConnectionActions.disconnected,
          payload: const {},
        ),
      );
    };
    _socketClient?.onError = (error) {
      _dispatchMessage(
        Message(
          domain: MessageDomains.connection,
          action: ConnectionActions.error,
          payload: {'message': error.toString()},
        ),
      );
    };
  }

  final SocketClient? _socketClient;
  final MessageBackend? _backend;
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
      final backend = _backend;
      if (backend != null) {
        if (backend is RealtimeMessageBackend) {
          final realtimeBackend = backend as RealtimeMessageBackend;
          _subscription = realtimeBackend.messageStream.listen(
            _dispatchMessage,
            onError: (Object error, StackTrace stackTrace) {
              AppLogger.error(
                'Coordinator observed backend message error',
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
        }
        _dispatchMessage(
          Message(
            domain: MessageDomains.connection,
            action: ConnectionActions.connected,
            payload: const {},
          ),
        );
        for (final message in await backend.start()) {
          _dispatchMessage(message);
        }
        _isStarted = true;
        AppLogger.debug(
          'Coordinator started with local backend',
          name: 'coordinator',
        );
        return;
      }

      final socketClient = _socketClient;
      if (socketClient == null) {
        _isStarted = true;
        return;
      }

      _subscription = socketClient.messageStream.listen(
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
      await socketClient.connect();
      _isStarted = true;
      AppLogger.debug('Coordinator started', name: 'coordinator');
    } catch (error) {
      AppLogger.error(
        'Coordinator failed to start',
        name: 'coordinator',
        error: error,
      );
      await _subscription?.cancel();
      _subscription = null;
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

    if (_socketClient != null) {
      await _socketClient.disconnect();
    }

    if (_backend != null) {
      await _backend.stop();
    }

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
    final backend = _backend;
    if (backend != null) {
      AppLogger.debug(
        'Handling outbound message locally ${message.domain}/${message.action}',
        name: 'coordinator',
      );
      for (final response in await backend.handle(message)) {
        _dispatchMessage(response);
      }
      return;
    }

    final socketClient = _socketClient;
    if (socketClient == null) {
      throw StateError('SocketClient is not configured');
    }

    AppLogger.debug(
      'Forwarding outbound message ${message.domain}/${message.action}',
      name: 'coordinator',
    );
    await socketClient.send(message);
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

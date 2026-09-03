import 'dart:async';

import '../message/messgae.dart';
import '../message/message_constants.dart';
import '../socket/socket_client.dart';
import 'message_backend.dart';

/// Adapts the external Rust daemon transport to the common backend contract.
class SocketMessageBackend implements MessageBackend {
  SocketMessageBackend({required String host, required int port})
    : _client = SocketClient(host: host, port: port);

  final SocketClient _client;
  final StreamController<Message> _messages = StreamController.broadcast();
  StreamSubscription<Message>? _subscription;

  @override
  Stream<Message> get messageStream => _messages.stream;

  @override
  Future<List<Message>> start() async {
    _subscription ??= _client.messageStream.listen(
      _messages.add,
      onError: _messages.addError,
    );
    _client.onDisconnected = () {
      if (!_messages.isClosed) {
        _messages.add(
          Message(
            domain: MessageDomains.connection,
            action: ConnectionActions.disconnected,
          ),
        );
      }
    };
    await _client.connect();
    return const [];
  }

  @override
  Future<List<Message>> handle(Message message) async {
    await _client.send(message);
    return const [];
  }

  @override
  Future<void> stop() async {
    await _client.disconnect();
    await _subscription?.cancel();
    _subscription = null;
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _client.dispose();
    await _messages.close();
  }
}

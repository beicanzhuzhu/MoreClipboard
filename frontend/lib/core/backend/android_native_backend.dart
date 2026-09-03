import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../message/messgae.dart';
import 'message_backend.dart';

/// Flutter-side adapter for the Kotlin daemon hosted by the Android app.
class AndroidNativeBackend implements MessageBackend {
  static const MethodChannel _commands = MethodChannel(
    'more_clipboard/native_backend',
  );
  static const EventChannel _events = EventChannel(
    'more_clipboard/native_events',
  );

  final StreamController<Message> _messages =
      StreamController<Message>.broadcast();
  StreamSubscription<Object?>? _nativeSubscription;

  @override
  Stream<Message> get messageStream => _messages.stream;

  @override
  Future<List<Message>> start() async {
    _nativeSubscription ??= _events.receiveBroadcastStream().listen(
      (event) => _messages.add(_decodeMessage(event)),
      onError: (Object error, StackTrace stackTrace) {
        _messages.addError(error, stackTrace);
      },
    );
    final raw = await _commands.invokeMethod<List<Object?>>('start');
    return (raw ?? const <Object?>[]).map(_decodeMessage).toList();
  }

  @override
  Future<List<Message>> handle(Message message) async {
    final raw = await _commands.invokeMethod<List<Object?>>(
      'handle',
      _encodeMessage(message),
    );
    return (raw ?? const <Object?>[]).map(_decodeMessage).toList();
  }

  @override
  Future<void> stop() async {
    await _nativeSubscription?.cancel();
    _nativeSubscription = null;
    await _commands.invokeMethod<void>('detach');
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _messages.close();
  }

  Map<String, Object?> _encodeMessage(Message message) => {
    'domain': message.domain,
    'action': message.action,
    'payload': message.payload,
    if (message.binaryData != null) 'binary_data': message.binaryData,
  };

  Message _decodeMessage(Object? raw) {
    if (raw is! Map) {
      throw FormatException('Native backend returned a non-map message');
    }
    final map = raw.cast<Object?, Object?>();
    final payload = (map['payload'] as Map?)?.cast<String, dynamic>() ?? const {};
    final binary = map['binary_data'];
    return Message(
      domain: map['domain'] as String? ?? '',
      action: map['action'] as String? ?? '',
      payload: payload,
      binaryData: binary is Uint8List ? binary : null,
    );
  }
}

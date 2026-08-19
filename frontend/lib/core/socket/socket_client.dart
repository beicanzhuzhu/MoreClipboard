import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import '../logging/app_logger.dart';
import '../message/messgae.dart';

class SocketClient {
  SocketClient({required this.host, required this.port});

  final String host;
  final int port;
  VoidCallback? onConnected;
  VoidCallback? onDisconnected;
  ValueChanged<Object>? onError;

  Socket? _socket;
  StreamSubscription<Uint8List>? _subscription;
  final StreamController<Message> _messageController =
      StreamController<Message>.broadcast();
  final BytesBuilder _buffer = BytesBuilder(copy: false);

  Stream<Message> get messageStream => _messageController.stream;

  Future<void> connect() async {
    if (_socket != null) return;

    AppLogger.debug('Connecting to $host:$port', name: 'socket');
    _socket = await Socket.connect(host, port);
    AppLogger.debug('Connected to $host:$port', name: 'socket');
    onConnected?.call();

    _subscription = _socket!.listen(
      _handleChunk,
      onError: _handleError,
      onDone: _handleDone,
      cancelOnError: false,
    );
  }

  Future<void> disconnect() async {
    AppLogger.debug('Disconnecting from $host:$port', name: 'socket');
    await _subscription?.cancel();
    _subscription = null;

    await _socket?.close();
    _socket = null;
    onDisconnected?.call();
  }

  Future<void> dispose() async {
    await disconnect();
    await _messageController.close();
  }

  Future<void> send(Message message) async {
    final socket = _socket;
    if (socket == null) {
      throw StateError('Socket is not connected');
    }

    final raw = jsonEncode(message.toJson());
    AppLogger.debug(
      'Sending ${message.domain}/${message.action} payloadKeys=${message.payload.keys.join(',')} binaryBytes=${message.binaryData?.length ?? 0}',
      name: 'socket',
    );
    final metadataBytes = utf8.encode(raw);
    final binaryData = message.binaryData;
    final frame = BytesBuilder(copy: false);
    frame.add(_uint32Bytes(metadataBytes.length));
    frame.add(_uint32Bytes(binaryData?.length ?? 0));
    frame.add(metadataBytes);
    if (binaryData != null && binaryData.isNotEmpty) {
      frame.add(binaryData);
    }
    socket.add(frame.takeBytes());
    await socket.flush();
  }

  void _handleChunk(Uint8List chunk) {
    _buffer.add(chunk);
    _drainFrames();
  }

  void _handleError(Object error, [StackTrace? stackTrace]) {
    AppLogger.error(
      'Socket stream error',
      name: 'socket',
      error: error,
      stackTrace: stackTrace,
    );
    onError?.call(error);
    _messageController.addError(error, stackTrace);
  }

  void _handleDone() {
    _socket = null;
    _subscription = null;
    AppLogger.debug('Socket stream closed', name: 'socket');
    onDisconnected?.call();
  }

  void _drainFrames() {
    Uint8List bytes = _buffer.takeBytes();
    int offset = 0;

    while (true) {
      if (bytes.length - offset < 8) {
        break;
      }

      final header = ByteData.sublistView(bytes, offset, offset + 8);
      final metadataLength = header.getUint32(0, Endian.big);
      final binaryLength = header.getUint32(4, Endian.big);
      final frameLength = 8 + metadataLength + binaryLength;
      if (bytes.length - offset < frameLength) {
        break;
      }

      final metadataStart = offset + 8;
      final metadataEnd = metadataStart + metadataLength;
      final binaryEnd = metadataEnd + binaryLength;
      final raw = utf8.decode(bytes.sublist(metadataStart, metadataEnd));
      final binaryData = binaryLength > 0
          ? Uint8List.sublistView(bytes, metadataEnd, binaryEnd)
          : null;

      try {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final message = Message.fromJson(
          json,
          binaryData: binaryData == null
              ? null
              : Uint8List.fromList(binaryData),
        );
        AppLogger.debug(
          'Received ${message.domain}/${message.action} metadataBytes=$metadataLength binaryBytes=$binaryLength',
          name: 'socket',
        );
        _messageController.add(message);
      } catch (e, st) {
        AppLogger.error(
          'Failed to parse socket frame',
          name: 'socket',
          error: e,
          stackTrace: st,
        );
        _messageController.addError(
          Exception('Failed to parse socket frame: $e'),
          st,
        );
      }

      offset = binaryEnd;
    }

    if (offset < bytes.length) {
      _buffer.add(bytes.sublist(offset));
    }
  }

  List<int> _uint32Bytes(int value) {
    final data = ByteData(4)..setUint32(0, value, Endian.big);
    return data.buffer.asUint8List();
  }
}
